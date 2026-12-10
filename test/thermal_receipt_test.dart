// Small (58 / 80 mm) receipts: the whole bill is printed. Pages are as tall
// as their content, never taller than the 297 mm driver page, items and the
// totals are never split, and the print actions send the roll size.
import 'dart:io';

import 'package:al_aqsa_cctv/domain/models/documents.dart';
import 'package:al_aqsa_cctv/domain/models/party.dart';
import 'package:al_aqsa_cctv/domain/services/purchase_service.dart';
import 'package:al_aqsa_cctv/printing/pdf_docs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';

import 'helpers.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() async => env.dispose());

  test('short and long receipts on 58 and 80 mm paper', () async {
    final app = env.app;
    final out = Platform.environment['RECEIPT_PDF_OUT'];
    final sup = await env.supplier();
    final ids = <String>[];
    for (var i = 1; i <= 28; i++) {
      final p = await env.product(
          i.isEven ? 'Item $i Hikvision DS-2CE76D0T-ITPFS 2MP Turbo HD Outdoor Bullet Camera with Night Vision' : 'Item $i Cable',
          cost: 100,
          price: 150 + i);
      ids.add(p.id);
    }
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [for (final id in ids) PurchaseLineInput(productId: id, qty: q(10), unitCost: rs(100))]);
    final c = await app.parties.create(
        kind: PartyKind.customer, name: 'Muhammad Abdul Rehman Qureshi Electronics and Solar Traders Rawalpindi', phone: '0300 1234567', address: 'Shop 12, Main Bazar');

    final short = await app.sales.complete(app.sales.newDraft().copyWith(items: [
      app.sales.lineFor(env.reload(ids[0]), qty: q(2)),
      app.sales.lineFor(env.reload(ids[1])),
    ]).copyWith(paidAtSale: rs(2 * 151 + 152)));

    final long = await app.sales.complete(app.sales.newDraft().copyWith(customerId: c.id, customerName: c.name, items: [
      for (final id in ids) app.sales.lineFor(env.reload(id), qty: q(2)).copyWith(discount: rs(5)),
      SaleItem.custom(kind: SaleLineKind.nonStock, name: 'Cable Clips', qty: q(500), unitPrice: rs(2), unit: 'pcs'),
      SaleItem.custom(kind: SaleLineKind.service, name: 'CCTV Installation Labour', qty: q(1), unitPrice: rs(3000), unit: 'job', worker: 'Aslam'),
    ], invoiceDiscount: rs(250)).copyWith(paidAtSale: rs(5000)));

    // Big amounts (solar system): GRAND TOTAL / BALANCE DUE must still print whole.
    final inv = await env.product('Solar Hybrid Inverter 10kW with Lithium Battery Bank', cost: 900000, price: 1250000);
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: inv.id, qty: q(2), unitCost: rs(900000))]);
    final big = await app.sales.complete(app.sales.newDraft().copyWith(customerId: c.id, customerName: c.name, items: [
      app.sales.lineFor(env.reload(inv.id), qty: q(2)),
    ]).copyWith(paidAtSale: rs(300000)));

    // Readable type: nothing on a roll receipt is smaller than 8.5 pt (58 mm)
    // or 9.5 pt (80 mm), and the totals are larger than the body text.
    for (final t in [RollType.thermal58, RollType.thermal80]) {
      expect(t.small >= 8.5 && t.body >= 9.5, isTrue);
      expect(t.paid > t.body && t.balance > t.paid && t.grand > t.balance, isTrue);
    }
    expect(RollType.thermal80.body > RollType.thermal58.body, isTrue);

    for (final paper in [PaperKind.thermal80, PaperKind.thermal58]) {
      final mm = paper == PaperKind.thermal58 ? 58.0 : 80.0;
      final s = await invoicePdf(app.ctx.settings, short, paper: paper);
      final r = rollReceipts[s]!;
      expect(r.pages, 1, reason: 'short bill: one page');
      expect((r.paper.width - (mm * PdfPageFormat.mm)).abs() < 0.01, isTrue);
      expect(r.paper.height < rollMaxPageMm * PdfPageFormat.mm, isTrue);
      expect(r.paper.height > 40 * PdfPageFormat.mm, isTrue, reason: 'height follows the content');
      expect((r.paper.marginLeft - (rollSideMarginMm(paper) * PdfPageFormat.mm)).abs() < 0.01, isTrue);

      final l = await invoicePdf(app.ctx.settings, long, customer: c, paper: paper, paid: app.sales.paidAgainst(long.id));
      final lr = rollReceipts[l]!;
      expect(lr.pages > 1, isTrue, reason: '30 lines continue on more paper');
      expect(lr.paper.height <= rollMaxPageMm * PdfPageFormat.mm + 0.01, isTrue, reason: 'no page taller than the driver page');

      // Printer set up exactly as asked: sent unchanged (same as the preview).
      expect(identical(await layoutRollForPrinter(l, lr.paper), l), isTrue);
      expect(identical(await layoutRollForPrinter(s, r.paper), s), isTrue);

      // Driver ignored the custom length and uses a 200 mm page: split again
      // so no part is longer than 200 mm (the end is not lost).
      final drv = PdfPageFormat(mm * PdfPageFormat.mm, 200 * PdfPageFormat.mm);
      final refit = await layoutRollForPrinter(l, drv);
      final rr = rollReceipts[refit]!;
      expect(identical(refit, l), isFalse);
      expect(rr.paper.height <= drv.height + 0.01, isTrue);
      expect(rr.pages > lr.pages, isTrue);
      // A short bill on a page shorter than itself is split too.
      final tiny = rollReceipts[await layoutRollForPrinter(s, PdfPageFormat(mm * PdfPageFormat.mm, 60 * PdfPageFormat.mm))]!;
      expect(tiny.paper.height <= 60 * PdfPageFormat.mm + 0.01, isTrue);
      expect(tiny.pages >= 2, isTrue);

      // Printer cannot print within 7 mm of the side / 6 mm of the top: laid
      // out again inside the printable area, never longer than the page asked for.
      final edge = PdfPageFormat(lr.paper.width, lr.paper.height, marginLeft: 7 * PdfPageFormat.mm, marginRight: 7 * PdfPageFormat.mm, marginTop: 6 * PdfPageFormat.mm);
      final wide = rollReceipts[await layoutRollForPrinter(l, edge)]!;
      expect(wide.paper.marginLeft >= 7 * PdfPageFormat.mm, isTrue);
      expect(wide.paper.marginTop >= 6 * PdfPageFormat.mm, isTrue);
      expect(wide.paper.height <= lr.paper.height + 0.01, isTrue);
      expect(wide.pages >= lr.pages, isTrue);
      final wideShort = rollReceipts[await layoutRollForPrinter(s, PdfPageFormat(r.paper.width, r.paper.height, marginLeft: 7 * PdfPageFormat.mm))]!;
      expect(wideShort.paper.height <= r.paper.height + 0.01, isTrue, reason: 'a wrapped short bill must not outgrow the requested length');
      if (out != null) await File('$out/refit200_${paper.name}.pdf').writeAsBytes(refit);

      if (out != null) {
        await File('$out/short_${paper.name}.pdf').writeAsBytes(s);
        await File('$out/long_${paper.name}.pdf').writeAsBytes(l);
        await File('$out/big_${paper.name}.pdf').writeAsBytes(await invoicePdf(app.ctx.settings, big, customer: c, paper: paper));
      }
    }

    // A4 is not a roll and is unchanged.
    final a4 = await invoicePdf(app.ctx.settings, long, customer: c);
    expect(rollReceipts[a4], isNull);
    if (out != null) await File('$out/a4_long.pdf').writeAsBytes(a4);
    expect(identical(await layoutRollForPrinter(a4, PdfPageFormat.a4), a4), isTrue);
  });
}
