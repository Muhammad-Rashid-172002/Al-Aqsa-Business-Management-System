// Automatic thermal receipt printing: only a sale completed moments ago in
// this run of the app prints, once, and only while the switch is on.
// Turning the switch on, editing, reloading or restarting never prints old
// invoices. Each "job" here is one call of the send callback (the POS hands
// the real thermal PDF to the printer inside it).
import 'dart:io';

import 'package:al_aqsa_cctv/core/money.dart';
import 'package:al_aqsa_cctv/core/password_hasher.dart';
import 'package:al_aqsa_cctv/data/migrations.dart';
import 'package:al_aqsa_cctv/data/store/hive_store.dart';
import 'package:al_aqsa_cctv/domain/models/documents.dart';
import 'package:al_aqsa_cctv/domain/models/party.dart';
import 'package:al_aqsa_cctv/domain/services/app_services.dart';
import 'package:al_aqsa_cctv/domain/services/auto_print_service.dart';
import 'package:al_aqsa_cctv/domain/services/catalog_service.dart';
import 'package:al_aqsa_cctv/domain/services/purchase_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() async => env.dispose());

  test('scenarios A-E: off = 0 jobs; switching on prints nothing old; each new invoice exactly once', () async {
    final app = env.app;
    final cam = await env.product('Dome Camera', cost: 3000, price: 4500);
    final sup = await env.supplier();
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cam.id, qty: q(100), unitCost: rs(3000))]);
    await app.settings.save({'receiptFormat': 'thermal80', 'printerName': 'POS-80'});

    final jobs = <String>[]; // sale numbers actually sent to the printer
    // What the POS does after every sale.
    Future<(Sale, AutoPrintResult)> sell() async {
      final d = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
      final s = await app.sales.complete(d.copyWith(paidAtSale: d.total));
      final r = await app.autoPrint.handleCompleted(s, () async {
        jobs.add(s.number);
        return true;
      });
      return (s, r);
    }

    // A. 10 invoices with automatic printing OFF -> 0 jobs.
    expect(app.ctx.settings.autoPrintReceipt, isFalse);
    final old = <Sale>[];
    for (var i = 0; i < 10; i++) {
      final (s, r) = await sell();
      old.add(s);
      expect(r, AutoPrintResult.switchOff);
    }
    expect(jobs, isEmpty);

    // B. Turn it ON -> 0 old invoices print (switching on runs no print at all).
    await app.settings.save({'autoPrintReceipt': true});
    expect(jobs, isEmpty);
    // Even if something handed an old invoice to the printer path, it is refused.
    for (final s in old) {
      expect(await app.autoPrint.handleCompleted(s, () async {
      jobs.add(s.number);
      return true;
    }), AutoPrintResult.notNew);
    }
    expect(jobs, isEmpty);

    // C. One new invoice -> only that one, once.
    final (c, rc) = await sell();
    expect(rc, AutoPrintResult.sent);
    expect(jobs, [c.number]);
    // The same invoice again (double callback, refresh, rebuild) -> no second job.
    expect(await app.autoPrint.handleCompleted(c, () async {
      jobs.add(c.number);
      return true;
    }), AutoPrintResult.notNew);
    expect(jobs, [c.number]);

    // D. 5 more -> exactly those 5, each once.
    final five = <String>[];
    for (var i = 0; i < 5; i++) {
      final (s, r) = await sell();
      expect(r, AutoPrintResult.sent);
      five.add(s.number);
    }
    expect(jobs, [c.number, ...five]);
    expect(jobs.toSet().length, jobs.length, reason: 'no invoice printed twice');
    expect(old.every((s) => !jobs.contains(s.number)), isTrue);

    // E. OFF again, one more invoice -> nothing.
    await app.settings.save({'autoPrintReceipt': false});
    final (e, re) = await sell();
    expect(re, AutoPrintResult.switchOff);
    expect(jobs.length, 6);
    expect(jobs.contains(e.number), isFalse);
    // ... and turning it back on does not print it either.
    await app.settings.save({'autoPrintReceipt': true});
    expect(await app.autoPrint.handleCompleted(e, () async {
      jobs.add(e.number);
      return true;
    }), AutoPrintResult.notNew);
    expect(jobs.length, 6);
    expect(app.autoPrint.printedSaleIds().length, 6);
  });

  test('editing an invoice, drafts, A4 format, a slow first job and a failed job never add prints', () async {
    final app = env.app;
    final cam = await env.product('Bullet Camera', cost: 3000, price: 4500);
    final sup = await env.supplier();
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: cam.id, qty: q(20), unitCost: rs(3000))]);
    await app.settings.save({'receiptFormat': 'thermal58', 'printerName': 'POS-58', 'autoPrintReceipt': true});
    var jobs = 0;
    Future<bool> send() async {
      jobs++;
      return true;
    }

    final d = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id), qty: q(2))]);
    final s = await app.sales.complete(d.copyWith(paidAtSale: d.total));
    expect(await app.autoPrint.handleCompleted(s, send), AutoPrintResult.sent);
    expect(jobs, 1);
    // Edit the completed invoice: the edited sale never prints by itself.
    final edited = await app.sales.editInvoice(s.id, items: [app.sales.lineFor(env.reload(cam.id), qty: q(1))], invoiceDiscount: const Money.zero(), reason: 'Customer took one');
    expect(await app.autoPrint.handleCompleted(edited, send), AutoPrintResult.notNew);
    // A held (draft) bill is not an invoice.
    final held = await app.sales.saveDraft(app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]));
    expect(await app.autoPrint.handleCompleted(held, send), AutoPrintResult.notNew);
    expect(jobs, 1);

    // Two calls for the same new sale at the same time (double trigger): one job.
    final d2 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
    final s2 = await app.sales.complete(d2.copyWith(paidAtSale: d2.total));
    final results = await Future.wait([
      app.autoPrint.handleCompleted(s2, () async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return send();
      }),
      app.autoPrint.handleCompleted(s2, send),
    ]);
    expect(results.where((r) => r == AutoPrintResult.sent).length, 1);
    expect(jobs, 2);

    // A failed job is reported, not retried; the invoice can be printed by hand.
    final d3 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
    final s3 = await app.sales.complete(d3.copyWith(paidAtSale: d3.total));
    expect(await app.autoPrint.handleCompleted(s3, () async => throw StateError('printer gone')), AutoPrintResult.failed);
    expect(await app.autoPrint.handleCompleted(s3, send), AutoPrintResult.notNew);
    expect(jobs, 2);

    // A4 receipt format: automatic printing is for 58/80 mm receipts only.
    await app.settings.save({'receiptFormat': 'a4'});
    final d4 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
    final s4 = await app.sales.complete(d4.copyWith(paidAtSale: d4.total));
    expect(await app.autoPrint.handleCompleted(s4, send), AutoPrintResult.notThermal);
    expect(jobs, 2);

    // A sale completed a while ago (e.g. POS left open) no longer counts as new.
    await app.settings.save({'receiptFormat': 'thermal80'});
    final d5 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
    final s5 = await app.sales.complete(d5.copyWith(paidAtSale: d5.total));
    env.clock.now = env.clock.now.add(const Duration(minutes: 5));
    expect(await app.autoPrint.handleCompleted(s5, send), AutoPrintResult.notNew);
    expect(jobs, 2);
  });

  test('scenario F: restart with the switch on prints no historical invoice', () async {
    await Hive.close();
    final root = await Directory.systemTemp.createTemp('aqsa_autoprint');
    final clock = TestClock();
    Future<(HiveStore, AppServices)> open() async {
      final store = await HiveStore.open(p.join(root.path, 'data'));
      await Migrator.run(store);
      final app = AppServices(store, localBackupDir: p.join(root.path, 'backups'), clock: clock.call, hasher: const PasswordHasher(iterations: 10));
      if (app.auth.findByUsername('owner') == null) await app.auth.createOwner(username: 'owner', password: 'secret123', displayName: 'Owner');
      await app.auth.openLocalSession();
      return (store, app);
    }

    var (store, app) = await open();
    final prod = await app.catalog.create(ProductInput(name: 'IP Camera', purchasePrice: rs(3000), sellingPrice: rs(4500)));
    final sup = await app.parties.create(kind: PartyKind.supplier, name: 'Test Supplier', phone: '0300');
    await app.purchases.create(supplierId: sup.id, date: clock.now, lines: [PurchaseLineInput(productId: prod.id, qty: q(10), unitCost: rs(3000))]);
    await app.settings.save({'receiptFormat': 'thermal80', 'printerName': 'POS-80', 'autoPrintReceipt': true});
    var jobs = 0;
    final sales = <Sale>[];
    for (var i = 0; i < 3; i++) {
      final d = app.sales.newDraft().copyWith(items: [app.sales.lineFor(app.catalog.byId(prod.id)!)]);
      final s = await app.sales.complete(d.copyWith(paidAtSale: d.total));
      sales.add(s);
      if (i == 0) {
        expect(await app.autoPrint.handleCompleted(s, () async => ++jobs > 0), AutoPrintResult.sent);
      }
    }
    expect(jobs, 1); // two sales were completed but never handed to the printer path
    await store.close();

    clock.now = clock.now.add(const Duration(seconds: 20)); // quick restart
    (store, app) = await open();
    expect(app.ctx.settings.autoPrintReceipt, isTrue, reason: 'the switch itself is saved');
    for (final s in sales) {
      final r = await app.autoPrint.handleCompleted(app.sales.byId(s.id)!, () async => ++jobs > 0);
      expect(r, AutoPrintResult.notNew, reason: '${s.number} is historical after a restart');
    }
    expect(jobs, 1);
    expect(app.autoPrint.wasAutoPrinted(sales.first.id), isTrue, reason: 'the printed log survives the restart');
    // A new sale after the restart still prints, once.
    final d = app.sales.newDraft().copyWith(items: [app.sales.lineFor(app.catalog.byId(prod.id)!)]);
    final s = await app.sales.complete(d.copyWith(paidAtSale: d.total));
    expect(await app.autoPrint.handleCompleted(s, () async => ++jobs > 0), AutoPrintResult.sent);
    expect(jobs, 2);
    expect(Money.sum(app.sales.list(status: DocStatus.completed).map((x) => x.total)), rs(4 * 4500), reason: 'sales themselves untouched');
    await store.close();
    await root.delete(recursive: true);
  });
}
