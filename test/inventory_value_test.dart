// Inventory valuation: "Current Stock Value" is the actual purchase cost of
// the saleable stock in the shop (each batch at its own cost, serial units at
// the cost of their own batch). Faulty, damaged and technician stock is
// valued separately. Selling stock never changes Supplier Payable; only
// supplier payments, purchase returns and supplier credits do.
import 'package:al_aqsa_cctv/core/money.dart';
import 'package:al_aqsa_cctv/domain/models/documents.dart';
import 'package:al_aqsa_cctv/domain/models/party.dart';
import 'package:al_aqsa_cctv/domain/services/permanent_delete_service.dart';
import 'package:al_aqsa_cctv/domain/services/purchase_service.dart';
import 'package:al_aqsa_cctv/domain/services/report_service.dart';
import 'package:al_aqsa_cctv/domain/services/technician_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() async => env.dispose());

  test('the client example: Rs 100,000 on credit, sell cost 20,000, pay supplier 30,000', () async {
    final app = env.app;
    final cam = await env.product('IP Camera', cost: 10000, price: 13000, serial: true);
    final dvr = await env.product('DVR 8ch', cost: 5000, price: 7000);
    final sup = await env.supplier('DEMO Valuation Supplier');
    // Purchase worth Rs 100,000, nothing paid (all on supplier credit).
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [
      PurchaseLineInput(productId: cam.id, qty: q(5), unitCost: rs(10000), serials: const ['VC1', 'VC2', 'VC3', 'VC4', 'VC5']),
      PurchaseLineInput(productId: dvr.id, qty: q(10), unitCost: rs(5000)),
    ]);
    var sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(100000));
    expect(sv.saleableQty, q(15));
    expect(app.parties.totalPayables(), rs(100000));

    // Sell products whose purchase cost is Rs 20,000 (1 camera + 2 DVRs), paid in full.
    final c = await env.customer('DEMO Valuation Grahak');
    final d = app.sales.newDraft().copyWith(customerId: c.id, customerName: c.name, items: [
      app.sales.lineFor(env.reload(cam.id), serials: const ['VC3']),
      app.sales.lineFor(env.reload(dvr.id), qty: q(2)),
    ]);
    final sale = await app.sales.complete(d.copyWith(paidAtSale: d.total));
    expect(sale.cogs, rs(20000));

    sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(80000), reason: 'stock value drops by the cost of what was sold');
    expect(sv.saleableQty, q(12));
    expect(app.inventory.stockValuation(), rs(80000));
    expect(app.parties.totalPayables(), rs(100000), reason: 'selling does not reduce supplier payable');
    // Profit uses the actual purchase cost: 13,000 + 2 x 7,000 - 20,000.
    final p = app.reports.profit(DateRange.thisMonth(env.clock.now));
    expect((p.netSales, p.cogs, p.grossProfit), (rs(27000), rs(20000), rs(7000)));

    // Pay the supplier Rs 30,000.
    await app.parties.addPayment(kind: PartyKind.supplier, partyId: sup.id, amount: rs(30000), method: PaymentMethod.cash);
    expect(app.parties.totalPayables(), rs(70000));
    expect(app.inventory.stockValueSummary().saleable, rs(80000), reason: 'paying the supplier does not change stock value');
    expect(app.integrity.check(), isEmpty);
  });

  test('batches at different costs: FIFO for normal stock, own batch for serial units', () async {
    final app = env.app;
    final cable = await env.product('Cable (m)', cost: 100, price: 200);
    final cam = await env.product('Dome', cost: 4000, price: 7000, serial: true);
    final sup = await env.supplier();
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cable.id, qty: q(10), unitCost: rs(100))]);
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cable.id, qty: q(10), unitCost: rs(150))]);
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cam.id, qty: q(1), unitCost: rs(4000), serials: const ['DA1'])]);
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cam.id, qty: q(1), unitCost: rs(6000), serials: const ['DB1'])]);
    expect(app.inventory.stockValueSummary().saleable, rs(1000 + 1500 + 4000 + 6000));

    final d = app.sales.newDraft().copyWith(items: [
      app.sales.lineFor(env.reload(cable.id), qty: q(15)),
      app.sales.lineFor(env.reload(cam.id), serials: const ['DB1']),
    ]);
    final s = await app.sales.complete(d.copyWith(paidAtSale: d.total));
    expect(s.items.map((e) => e.cogs).toList(), [rs(10 * 100 + 5 * 150), rs(6000)]);
    final sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(5 * 150 + 4000), reason: 'remaining: 5 m of the Rs 150 batch + DA1 at Rs 4,000');
    expect(sv.saleableQty, q(6));
    expect(app.integrity.check(), isEmpty);
  });

  test('saleable, faulty, damaged and technician stock kept apart; non-stock and labour never counted', () async {
    final app = env.app;
    final cam = await env.product('Bullet', cost: 3000, price: 5000, serial: true);
    final adp = await env.product('Adapter', cost: 200, price: 400);
    final sup = await env.supplier();
    final pur = await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [
      PurchaseLineInput(productId: cam.id, qty: q(4), unitCost: rs(3000), serials: const ['B1', 'B2', 'B3', 'B4']),
      PurchaseLineInput(productId: adp.id, qty: q(10), unitCost: rs(200)),
    ]);
    expect(app.inventory.stockValueSummary().saleable, rs(12000 + 2000));

    // A sale with screws (non-stock) and installation labour: only the stock lines move value.
    final c = await env.customer();
    final d = app.sales.newDraft().copyWith(customerId: c.id, customerName: c.name, items: [
      app.sales.lineFor(env.reload(cam.id), qty: q(2), serials: const ['B1', 'B2']),
      app.sales.lineFor(env.reload(adp.id), qty: q(3)),
      SaleItem.custom(kind: SaleLineKind.nonStock, name: 'Screws', qty: q(1), unitPrice: rs(300), unit: 'box'),
      SaleItem.custom(kind: SaleLineKind.service, name: 'Installation', qty: q(1), unitPrice: rs(1500), unit: 'job'),
    ]);
    final sale = await app.sales.complete(d.copyWith(paidAtSale: d.total));
    var sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(2 * 3000 + 7 * 200));
    expect(sv.total, rs(2 * 3000 + 7 * 200), reason: 'screws and labour add nothing to stock value');

    // Customer returns: B1 saleable (back at its own cost), B2 faulty, 1 adapter damaged, 1 adapter faulty.
    await app.sales.createReturn(saleId: sale.id, reason: 'Test returns', lines: [
      ReturnLineInput(productId: cam.id, qty: q(1), serials: const ['B1']),
      ReturnLineInput(productId: cam.id, qty: q(1), serials: const ['B2'], condition: 'faulty'),
    ]);
    await app.sales.createReturn(saleId: sale.id, reason: 'Adapter returns', lines: [
      ReturnLineInput(productId: adp.id, qty: q(1), condition: 'damaged'),
      ReturnLineInput(productId: adp.id, qty: q(1), condition: 'inspect'),
    ]);
    sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(3 * 3000 + 7 * 200));
    expect((sv.faulty, sv.faultyQty), (rs(3000 + 200), q(2)));
    expect((sv.damaged, sv.damagedQty), (rs(200), q(1)));
    expect(app.parties.totalPayables(), pur.total, reason: 'customer returns do not touch the supplier');

    // Shop damage moves saleable value into damaged at the unit's own cost.
    await app.inventory.markDamaged(cam.id, q(1), 'Dropped', serialKeys: [app.serials.find('B3')!.key]);
    await app.inventory.markDamaged(adp.id, q(2), 'Broken');
    sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(2 * 3000 + 5 * 200));
    expect((sv.damaged, sv.damagedQty), (rs(3000 + 200 + 400), q(4)));

    // Material issued to a technician leaves saleable stock but is valued separately.
    final t = await app.technicians.create(name: 'Test Tech');
    await app.technicians.issue(technicianId: t.id, lines: [IssueLine(productId: adp.id, qty: q(2))]);
    sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(2 * 3000 + 3 * 200));
    expect((sv.withTechnicians, sv.withTechniciansQty), (rs(400), q(2)));
    expect(sv.saleableQty, q(5));
    expect(app.integrity.check(), isEmpty);
  });

  test('purchase return and supplier payment reduce payable; adjustments and deletion update value', () async {
    final app = env.app;
    final nvr = await env.product('NVR', cost: 9000, price: 12000, serial: true);
    final hdd = await env.product('HDD 1TB', cost: 6000, price: 8000);
    final sup = await env.supplier();
    final pur = await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [
      PurchaseLineInput(productId: hdd.id, qty: q(5), unitCost: rs(6000)),
    ]);
    expect(app.parties.totalPayables(), rs(30000));
    expect(app.inventory.stockValueSummary().saleable, rs(30000));

    // Return 1 HDD to the supplier on account: stock value and payable both drop.
    await app.purchases.createReturn(purchaseId: pur.id, reason: 'Defective', lines: [ReturnLineInput(productId: hdd.id, qty: q(1))]);
    expect(app.inventory.stockValueSummary().saleable, rs(24000));
    expect(app.parties.totalPayables(), rs(24000));

    // Stock count adjustment: 4 counted as 3 -> one unit's cost leaves stock value; payable unchanged.
    await app.inventory.adjustTo(hdd.id, q(3), 'Count correction');
    expect(app.inventory.stockValueSummary().saleable, rs(18000));
    expect(app.parties.totalPayables(), rs(24000));

    // Opening stock of a product, then permanently deleted: its value is gone.
    await app.purchases.addSerialStock(productId: nvr.id, serials: const ['NV1', 'NV2'], unitCost: rs(9000), date: env.clock.now, reason: 'Opening stock');
    expect(app.inventory.stockValueSummary().saleable, rs(18000 + 18000));
    await app.erase.deletePermanently(DeletableKind.product, nvr.id);
    final sv = app.inventory.stockValueSummary();
    expect(sv.saleable, rs(18000));
    expect(sv.saleableQty, q(3));
    expect(app.integrity.check(), isEmpty);
  });

  test('stock value with no purchases is zero', () async {
    final sv = env.app.inventory.stockValueSummary();
    expect((sv.saleable, sv.faulty, sv.damaged, sv.withTechnicians), (const Money.zero(), const Money.zero(), const Money.zero(), const Money.zero()));
  });
}
