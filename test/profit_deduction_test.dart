// Manual profit deductions: the owner takes an amount off one month's net
// profit. The original net profit is unchanged; deductions are kept in their
// own records, subtracted once (Adjusted Profit) and never touch sales,
// purchases, expenses, ledgers or stock.
import 'dart:io';

import 'package:al_aqsa_cctv/core/errors.dart';
import 'package:al_aqsa_cctv/core/money.dart';
import 'package:al_aqsa_cctv/core/password_hasher.dart';
import 'package:al_aqsa_cctv/data/migrations.dart';
import 'package:al_aqsa_cctv/data/store/data_store.dart';
import 'package:al_aqsa_cctv/data/store/hive_store.dart';
import 'package:al_aqsa_cctv/domain/models/json_utils.dart';
import 'package:al_aqsa_cctv/domain/models/user.dart';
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

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() async => env.dispose());

  final march = DateRange(DateTime(2026, 3), dayEnd(DateTime(2026, 3, 31)));
  final feb = DateRange(DateTime(2026, 2), dayEnd(DateTime(2026, 2, 28)));

  /// A March with net profit exactly Rs 100,000 (one sale: 150,000 − cost 50,000), on credit both ways.
  Future<void> profitOf100k() async {
    final app = env.app;
    final nvr = await env.product('Solar Inverter', cost: 50000, price: 150000);
    final sup = await env.supplier();
    await app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: nvr.id, qty: q(2), unitCost: rs(50000))]);
    final c = await env.customer();
    await app.sales.complete(app.sales.newDraft().copyWith(customerId: c.id, customerName: c.name, items: [app.sales.lineFor(env.reload(nvr.id))]));
  }

  test('the example: net profit 100,000 − deduction 20,000 = adjusted 80,000; nothing else changes', () async {
    final app = env.app;
    await profitOf100k();
    final before = app.reports.financials(march);
    expect(before.netOperatingProfit, rs(100000));
    final snap = (app.parties.totalPayables(), app.parties.totalReceivables(), app.inventory.stockValuation(), app.reports.salesTotal(march), app.reports.purchaseTotal(march),
        app.expenses.total(), app.ctx.store.keys(Boxes.ledger).length, app.reports.profit(march).grossProfit);

    final d = await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 8), reason: 'Owner drawings', notes: 'Cash taken home');
    final f = app.reports.financials(march);
    expect(f.netOperatingProfit, rs(100000), reason: 'original net profit unchanged');
    expect(f.manualDeductions, rs(20000));
    expect(f.adjustedProfit, rs(80000));
    expect(f.expenses, before.expenses, reason: 'a deduction is not an expense');
    expect((app.parties.totalPayables(), app.parties.totalReceivables(), app.inventory.stockValuation(), app.reports.salesTotal(march), app.reports.purchaseTotal(march),
        app.expenses.total(), app.ctx.store.keys(Boxes.ledger).length, app.reports.profit(march).grossProfit), snap);
    expect(app.profitDeductions.byId(d.id)!.number, 'PD-0001');

    // Reports: P&L shows the three figures separately; deduction counted once.
    final b = ReportBuilder(app);
    final pl = b.build(ReportKind.profitLoss, march);
    double? v(String label) => pl.rows.firstWhere((r) => r[0] == label)[1] as double?;
    expect(v('NET OPERATING PROFIT'), 100000.0);
    expect(v('Original Net Profit'), 100000.0);
    expect(v('Total Manual Deductions'), -20000.0);
    expect(v('ADJUSTED PROFIT'), 80000.0);
    expect(pl.rows.where((r) => '${r[0]}'.contains('Owner drawings')).length, 1);
    final monthly = b.build(ReportKind.businessMonthly, march);
    final h = monthly.headers;
    final row = monthly.rows.single;
    expect(row[h.indexOf('Net Operating Profit')], 100000.0);
    expect(row[h.indexOf('Manual Profit Deductions')], 20000.0);
    expect(row[h.indexOf('Adjusted Profit')], 80000.0);
    expect(row.length, h.length);
    expect(monthly.footer.single[h.indexOf('Manual Profit Deductions')], 20000.0);
    expect(app.integrity.check(), isEmpty);
  });

  test('monthly filtering: a deduction only affects its own month', () async {
    final app = env.app;
    await profitOf100k();
    await app.profitDeductions.create(amount: rs(5000), date: DateTime(2026, 2, 20), reason: 'February adjustment');
    await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 1), reason: 'Owner drawings');
    await app.profitDeductions.create(amount: rs(3000), date: DateTime(2026, 3, 10), reason: 'Unrecorded breakage');
    expect(app.reports.financials(march).manualDeductions, rs(23000));
    expect(app.reports.financials(march).adjustedProfit, rs(77000));
    expect(app.reports.financials(feb).manualDeductions, rs(5000));
    expect(app.profitDeductions.list(month: DateTime(2026, 3, 15)).map((d) => d.amount).toList(), [rs(3000), rs(20000)], reason: 'newest first');
    expect(app.profitDeductions.totalForMonth(DateTime(2026, 2)), rs(5000));
    // Year view counts each deduction once.
    expect(app.reports.financials(DateRange(DateTime(2026), dayEnd(DateTime(2026, 12, 31)))).manualDeductions, rs(28000));
    expect(app.reports.yearByMonth(2026, upTo: env.clock.now).map((m) => m.manualDeductions).toList(), [const Money.zero(), rs(5000), rs(23000)]);
    // A future date is refused.
    expect(await err(() => app.profitDeductions.create(amount: rs(100), date: DateTime(2026, 3, 11), reason: 'Later')) is ValidationException, isTrue);
  });

  test('editing: amount and date change the right month; history kept; duplicates caught', () async {
    final app = env.app;
    await profitOf100k();
    final d = await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 5), reason: 'Owner drawings');

    // Same month, same amount, same reason (any spacing / case) = probable duplicate.
    final dup = await err(() => app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 9), reason: '  owner   DRAWINGS '));
    expect(dup is DuplicateDeductionException, isTrue);
    expect((dup as DuplicateDeductionException).existing.id, d.id);
    expect(app.reports.financials(march).manualDeductions, rs(20000), reason: 'refused duplicate not saved');
    // Confirmed on purpose: saved.
    final second = await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 9), reason: 'Owner drawings', allowDuplicate: true);
    expect(app.reports.financials(march).manualDeductions, rs(40000));

    // Edit amount.
    await app.profitDeductions.update(d.id, amount: rs(15000), date: DateTime(2026, 3, 5), reason: 'Owner drawings');
    expect(app.reports.financials(march).manualDeductions, rs(35000));
    expect(app.reports.financials(march).adjustedProfit, rs(65000));
    final e1 = app.profitDeductions.byId(d.id)!;
    expect(e1.history.map((x) => x.action).toList(), ['created', 'edited']);
    expect(e1.history.last.summary.contains('20,000'), isTrue);

    // Editing into a duplicate of another entry is caught too.
    expect(await err(() => app.profitDeductions.update(second.id, amount: rs(15000), date: DateTime(2026, 3, 9), reason: 'Owner drawings')) is DuplicateDeductionException, isTrue);

    // Move to February: March goes back up, February goes down.
    await app.profitDeductions.update(d.id, amount: rs(15000), date: DateTime(2026, 2, 27), reason: 'Owner drawings');
    expect(app.reports.financials(march).manualDeductions, rs(20000));
    expect(app.reports.financials(feb).manualDeductions, rs(15000));
    // No change = no new history line.
    await app.profitDeductions.update(d.id, amount: rs(15000), date: DateTime(2026, 2, 27), reason: 'Owner drawings');
    expect(app.profitDeductions.byId(d.id)!.history.length, 3);

    // Validation.
    expect(await err(() => app.profitDeductions.create(amount: rs(0), date: DateTime(2026, 3, 1), reason: 'x')) is ValidationException, isTrue);
    expect(await err(() => app.profitDeductions.create(amount: rs(100), date: DateTime(2026, 3, 1), reason: '  ')) is ValidationException, isTrue);
  });

  test('deleting: profit goes back up, record kept with history, never counted', () async {
    final app = env.app;
    await profitOf100k();
    final d = await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 5), reason: 'Owner drawings');
    await app.profitDeductions.create(amount: rs(1000), date: DateTime(2026, 3, 6), reason: 'Tea and misc');
    await app.profitDeductions.delete(d.id, reason: 'Entered by mistake');
    final f = app.reports.financials(march);
    expect((f.netOperatingProfit, f.manualDeductions, f.adjustedProfit), (rs(100000), rs(1000), rs(99000)));
    expect(app.profitDeductions.list(month: DateTime(2026, 3)).length, 1);
    final kept = app.profitDeductions.list(month: DateTime(2026, 3), includeDeleted: true).firstWhere((x) => x.id == d.id);
    expect(kept.deleted, isTrue);
    expect(kept.history.last.action, 'deleted');
    expect(kept.history.last.summary, 'Entered by mistake');
    // Deleting twice changes nothing; a deleted deduction cannot be edited.
    await app.profitDeductions.delete(d.id);
    expect(app.profitDeductions.byId(d.id)!.history.length, 2);
    expect(await err(() => app.profitDeductions.update(d.id, amount: rs(5), date: DateTime(2026, 3, 5), reason: 'x')) is BusinessException, isTrue);
    // The same deduction can be entered again after the old one was deleted (not a duplicate).
    await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 5), reason: 'Owner drawings');
    expect(app.reports.financials(march).manualDeductions, rs(21000));
    // P&L lists only live deductions.
    final pl = ReportBuilder(app).build(ReportKind.profitLoss, march);
    expect(pl.rows.where((r) => '${r[0]}'.startsWith('Less: PD-')).length, 2);
  });

  test('only the owner can add, edit or delete deductions', () async {
    final app = env.app;
    final d = await app.profitDeductions.create(amount: rs(2500), date: DateTime(2026, 3, 2), reason: 'Owner drawings');
    await app.auth.createUser(username: 'counter', password: 'counter1', displayName: 'Counter', role: UserRole.staff);
    app.auth.logout();
    await app.auth.login('counter', 'counter1');
    expect(await err(() => app.profitDeductions.create(amount: rs(1), date: DateTime(2026, 3, 2), reason: 'x')) is PermissionException, isTrue);
    expect(await err(() => app.profitDeductions.update(d.id, amount: rs(1), date: DateTime(2026, 3, 2), reason: 'x')) is PermissionException, isTrue);
    expect(await err(() => app.profitDeductions.delete(d.id)) is PermissionException, isTrue);
    app.auth.logout();
    await app.auth.login('owner', 'secret123');
    expect(app.profitDeductions.list(month: DateTime(2026, 3)).single.amount, rs(2500));
    expect(app.reports.financials(march).manualDeductions, rs(2500));
  });

  test('deductions are saved in the local database: still there after a restart, editable and deletable', () async {
    await Hive.close();
    final root = await Directory.systemTemp.createTemp('aqsa_deduction_restart');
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
    final d = await app.profitDeductions.create(amount: rs(20000), date: DateTime(2026, 3, 4), reason: 'Owner drawings', notes: 'restart test');
    await app.profitDeductions.create(amount: rs(700), date: DateTime(2026, 3, 5), reason: 'Misc');
    await store.close();

    (store, app) = await open();
    final back = app.profitDeductions.byId(d.id)!;
    expect((back.amount, back.reason, back.notes, back.number), (rs(20000), 'Owner drawings', 'restart test', 'PD-0001'));
    expect(app.reports.financials(march).manualDeductions, rs(20700));
    await app.profitDeductions.update(d.id, amount: rs(18000), date: DateTime(2026, 3, 4), reason: 'Owner drawings');
    await app.profitDeductions.delete(app.profitDeductions.list(month: DateTime(2026, 3)).firstWhere((x) => x.reason == 'Misc').id);
    final third = await app.profitDeductions.create(amount: rs(100), date: DateTime(2026, 3, 6), reason: 'After restart');
    expect(third.number, 'PD-0003', reason: 'numbering continues; no number reused');
    await store.close();

    (store, app) = await open();
    expect(app.reports.financials(march).manualDeductions, rs(18100));
    expect(app.profitDeductions.list(month: DateTime(2026, 3), includeDeleted: true).length, 3);
    await store.close();
    await root.delete(recursive: true);
  });
}
