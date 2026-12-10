// Profit month chosen separately from the entry date: a November deduction
// entered on 5 December reduces November's net profit only; December is
// unchanged. Editing, deleting, duplicates, old records and restarts.
import 'dart:io';

import 'package:al_aqsa_cctv/core/errors.dart';
import 'package:al_aqsa_cctv/core/money.dart';
import 'package:al_aqsa_cctv/core/password_hasher.dart';
import 'package:al_aqsa_cctv/data/migrations.dart';
import 'package:al_aqsa_cctv/data/store/data_store.dart';
import 'package:al_aqsa_cctv/data/store/hive_store.dart';
import 'package:al_aqsa_cctv/domain/models/json_utils.dart';
import 'package:al_aqsa_cctv/domain/services/app_services.dart';
import 'package:al_aqsa_cctv/domain/services/profit_deduction_service.dart';
import 'package:al_aqsa_cctv/domain/services/purchase_service.dart';
import 'package:al_aqsa_cctv/domain/services/report_service.dart';
import 'package:al_aqsa_cctv/domain/services/report_tables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

Future<Object?> err(Future<Object?> Function() f) async {
  try {
    await f();
    return null;
  } catch (e) {
    return e;
  }
}

DateRange month(int y, int m) => DateRange(DateTime(y, m), dayEnd(DateTime(y, m + 1, 0)));

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() async => env.dispose());

  final nov = month(2026, 11);
  final dec = month(2026, 12);

  /// November net profit Rs 100,000 and December net profit Rs 30,000.
  Future<void> novAndDec() async {
    final app = env.app;
    final inv = await env.product('Solar Inverter', cost: 50000, price: 150000);
    final cam = await env.product('Dome Camera', cost: 10000, price: 40000);
    final sup = await env.supplier();
    env.clock.now = DateTime(2026, 11, 10, 11);
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [
      PurchaseLineInput(productId: inv.id, qty: q(1), unitCost: rs(50000)),
      PurchaseLineInput(productId: cam.id, qty: q(1), unitCost: rs(10000)),
    ]);
    final d1 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(inv.id))]);
    await app.sales.complete(d1.copyWith(paidAtSale: d1.total));
    env.clock.now = DateTime(2026, 12, 2, 12);
    final d2 = app.sales.newDraft().copyWith(items: [app.sales.lineFor(env.reload(cam.id))]);
    await app.sales.complete(d2.copyWith(paidAtSale: d2.total));
    env.clock.now = DateTime(2026, 12, 5, 16, 30); // owner closes November's accounts on 5 December
  }

  test('November deduction entered on 5 December: November 100,000 -> 80,000, December unchanged', () async {
    final app = env.app;
    await novAndDec();
    expect((app.reports.financials(nov).netOperatingProfit, app.reports.financials(dec).netOperatingProfit), (rs(100000), rs(30000)));
    final decBefore = app.reports.financials(dec);
    final snap = (app.parties.totalPayables(), app.parties.totalReceivables(), app.inventory.stockValuation(), app.ctx.store.keys(Boxes.sales).length, app.ctx.store.keys(Boxes.ledger).length);

    final d = await app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 11), reason: 'Owner drawings for November', notes: 'Closing November');
    expect(d.date, DateTime(2026, 12, 5, 16, 30), reason: 'entry date = the day it was entered');
    expect(d.month, DateTime(2026, 11), reason: 'profit month = November');

    final n = app.reports.financials(nov);
    expect((n.netOperatingProfit, n.manualDeductions, n.adjustedProfit), (rs(100000), rs(20000), rs(80000)));
    final dd = app.reports.financials(dec);
    expect((dd.netOperatingProfit, dd.manualDeductions, dd.adjustedProfit), (decBefore.netOperatingProfit, const Money.zero(), rs(30000)), reason: 'December profit unchanged');
    // "This month" view on 5 December (1-5 Dec) is unchanged too.
    expect(app.reports.financials(DateRange.thisMonth(env.clock.now)).manualDeductions, const Money.zero());
    expect((app.parties.totalPayables(), app.parties.totalReceivables(), app.inventory.stockValuation(), app.ctx.store.keys(Boxes.sales).length, app.ctx.store.keys(Boxes.ledger).length), snap);

    // Reports: November P&L shows it with both dates; December P&L has none.
    final b = ReportBuilder(app);
    final plNov = b.build(ReportKind.profitLoss, nov);
    double? v(List<List<Object?>> rows, String label) => rows.firstWhere((r) => r[0] == label)[1] as double?;
    expect(v(plNov.rows, 'Original Net Profit'), 100000.0);
    expect(v(plNov.rows, 'Total Manual Deductions'), -20000.0);
    expect(v(plNov.rows, 'ADJUSTED PROFIT'), 80000.0);
    expect(plNov.rows.where((r) => '${r[0]}'.contains('for 11-2026 (entered 05-12-2026)')).length, 1);
    final plDec = b.build(ReportKind.profitLoss, dec);
    expect(v(plDec.rows, 'Total Manual Deductions'), 0.0);
    expect(v(plDec.rows, 'ADJUSTED PROFIT'), 30000.0);
    // Monthly business report for Nov-Dec: November row only; counted once in the total.
    final mb = b.build(ReportKind.businessMonthly, DateRange(DateTime(2026, 11), dec.to));
    final col = mb.headers.indexOf('Manual Profit Deductions');
    final adj = mb.headers.indexOf('Adjusted Profit');
    expect(mb.rows.map((r) => r[col]).toList(), [20000.0, 0.0]);
    expect(mb.rows.map((r) => r[adj]).toList(), [80000.0, 30000.0]);
    expect(mb.footer.single[col], 20000.0);
    // Daily report: not on 5 December (the entry day); once, on 1 November.
    final daily = b.build(ReportKind.businessDaily, DateRange(DateTime(2026, 11), dec.to));
    final dcol = daily.headers.indexOf('Manual Profit Deductions');
    expect(daily.rows.where((r) => r[dcol] != 0.0).map((r) => r[0]).toList(), ['2026-11-01']);
    expect(daily.footer.single[dcol], 20000.0);
    expect(app.reports.yearByMonth(2026, upTo: env.clock.now).map((m) => m.manualDeductions).where((x) => !x.isZero).toList(), [rs(20000)]);
    expect(app.integrity.check(), isEmpty);
  });

  test('any past month and year, or the current month; never a future month or entry date', () async {
    final app = env.app;
    env.clock.now = DateTime(2026, 12, 5, 9);
    await app.profitDeductions.create(amount: rs(1000), month: DateTime(2025, 3, 17), reason: 'Old year adjustment');
    await app.profitDeductions.create(amount: rs(2000), month: DateTime(2026, 12), reason: 'This month');
    await app.profitDeductions.create(amount: rs(3000), date: DateTime(2026, 11, 30), month: DateTime(2026, 10), reason: 'Backdated entry');
    expect(app.profitDeductions.totalForMonth(DateTime(2025, 3)), rs(1000));
    expect(app.profitDeductions.list(month: DateTime(2025, 3)).single.month, DateTime(2025, 3), reason: 'stored as the first of the month');
    expect(app.reports.financials(month(2026, 12)).manualDeductions, rs(2000));
    expect(app.reports.financials(month(2026, 10)).manualDeductions, rs(3000));
    expect(app.profitDeductions.months(), [DateTime(2026, 12), DateTime(2026, 10), DateTime(2025, 3)]);
    expect(await err(() => app.profitDeductions.create(amount: rs(5), month: DateTime(2027, 1), reason: 'Next month')) is ValidationException, isTrue);
    expect(await err(() => app.profitDeductions.create(amount: rs(5), date: DateTime(2026, 12, 6), month: DateTime(2026, 11), reason: 'Tomorrow')) is ValidationException, isTrue);
    expect(app.profitDeductions.list().length, 3);
  });

  test('editing moves the deduction between months; deleting restores the right month; history kept', () async {
    final app = env.app;
    await novAndDec();
    final d = await app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 11), reason: 'Owner drawings');

    // Wrong month chosen at first: move it to October; entry date stays 5 December.
    await app.profitDeductions.update(d.id, amount: rs(20000), date: d.date, month: DateTime(2026, 10), reason: 'Owner drawings');
    var e = app.profitDeductions.byId(d.id)!;
    expect((e.month, e.date), (DateTime(2026, 10), DateTime(2026, 12, 5, 16, 30)));
    expect(e.history.last.summary.contains('month Nov 2026 → Oct 2026'), isTrue);
    expect(app.reports.financials(nov).adjustedProfit, rs(100000));
    expect(app.reports.financials(month(2026, 10)).manualDeductions, rs(20000));

    // Back to November with a new amount.
    await app.profitDeductions.update(d.id, amount: rs(25000), date: d.date, month: DateTime(2026, 11), reason: 'Owner drawings');
    expect(app.reports.financials(nov).adjustedProfit, rs(75000));
    expect(app.reports.financials(month(2026, 10)).manualDeductions, const Money.zero());
    expect(app.reports.financials(dec).adjustedProfit, rs(30000));

    // Delete: November goes back to 100,000; December still unchanged; full history kept.
    await app.profitDeductions.delete(d.id, reason: 'Entered twice');
    expect(app.reports.financials(nov).adjustedProfit, rs(100000));
    expect(app.reports.financials(dec).adjustedProfit, rs(30000));
    e = app.profitDeductions.list(month: DateTime(2026, 11), includeDeleted: true).single;
    expect(e.history.map((h) => h.action).toList(), ['created', 'edited', 'edited', 'deleted']);
    expect(app.profitDeductions.list(month: DateTime(2026, 11)), isEmpty);
  });

  test('duplicates are per profit month, whatever the entry date', () async {
    final app = env.app;
    env.clock.now = DateTime(2026, 12, 5, 9);
    final first = await app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 11), reason: 'Owner drawings');
    env.clock.now = DateTime(2026, 12, 7, 9);
    final dup = await err(() => app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 11), reason: 'owner  drawings'));
    expect(dup is DuplicateDeductionException && dup.existing.id == first.id, isTrue);
    // Same amount and reason for another month is not a duplicate.
    await app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 12), reason: 'Owner drawings');
    // Moving the December one into November is caught too.
    final decOne = app.profitDeductions.list(month: DateTime(2026, 12)).single;
    expect(await err(() => app.profitDeductions.update(decOne.id, amount: rs(20000), date: decOne.date, month: DateTime(2026, 11), reason: 'Owner drawings')) is DuplicateDeductionException, isTrue);
    expect((app.profitDeductions.totalForMonth(DateTime(2026, 11)), app.profitDeductions.totalForMonth(DateTime(2026, 12))), (rs(20000), rs(20000)));
  });

  test('deductions saved before the profit month existed keep their month (from their date)', () async {
    final app = env.app;
    env.clock.now = DateTime(2026, 12, 5, 9);
    // An old-format record: no 'month' key.
    final uow = app.ctx.uow()
      ..put(Boxes.profitDeductions, 'old1', {
        'id': 'old1',
        'number': 'PD-0001',
        'date': DateTime(2026, 10, 14).toIso8601String(),
        'amount': rs(1234).toJson(),
        'reason': 'Saved by the first version',
        'notes': '',
        'deleted': false,
        'createdBy': '',
        'createdAt': DateTime(2026, 10, 14).toIso8601String(),
        'updatedAt': DateTime(2026, 10, 14).toIso8601String(),
        'history': [],
      });
    await uow.commit();
    expect(app.profitDeductions.byId('old1')!.month, DateTime(2026, 10));
    expect(app.reports.financials(month(2026, 10)).manualDeductions, rs(1234));
    expect(app.reports.financials(month(2026, 12)).manualDeductions, const Money.zero());
    // Editing it writes the month explicitly.
    await app.profitDeductions.update('old1', amount: rs(1234), date: DateTime(2026, 10, 14), month: DateTime(2026, 9), reason: 'Saved by the first version');
    expect(app.ctx.store.read(Boxes.profitDeductions, 'old1')!['month'], DateTime(2026, 9).toIso8601String());
    expect(app.reports.financials(month(2026, 9)).manualDeductions, rs(1234));
  });

  test('restart: entry date and profit month both kept; old months still reported', () async {
    await Hive.close();
    final root = await Directory.systemTemp.createTemp('aqsa_deduction_month');
    final clock = TestClock()..now = DateTime(2026, 12, 5, 16, 30);
    Future<(HiveStore, AppServices)> open() async {
      final store = await HiveStore.open(p.join(root.path, 'data'));
      await Migrator.run(store);
      final app = AppServices(store, localBackupDir: p.join(root.path, 'backups'), clock: clock.call, hasher: const PasswordHasher(iterations: 10));
      if (app.auth.findByUsername('owner') == null) await app.auth.createOwner(username: 'owner', password: 'secret123', displayName: 'Owner');
      await app.auth.openLocalSession();
      return (store, app);
    }

    var (store, app) = await open();
    final d = await app.profitDeductions.create(amount: rs(20000), month: DateTime(2026, 11), reason: 'Owner drawings for November');
    await store.close();

    clock.now = DateTime(2027, 2, 1, 10); // months later: November is long over
    (store, app) = await open();
    final back = app.profitDeductions.byId(d.id)!;
    expect((back.date, back.month, back.amount), (DateTime(2026, 12, 5, 16, 30), DateTime(2026, 11), rs(20000)));
    expect(app.reports.financials(nov).manualDeductions, rs(20000));
    expect(app.reports.financials(dec).manualDeductions, const Money.zero());
    await store.close();
    await root.delete(recursive: true);
  });
}
