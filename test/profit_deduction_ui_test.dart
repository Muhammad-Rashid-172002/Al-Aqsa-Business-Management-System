// UI: Dashboard Monthly Net Profit card -> Deduct Amount -> the card shows
// original, deductions and adjusted profit at once; history edit and delete.
import 'package:al_aqsa_cctv/domain/services/purchase_service.dart';
import 'package:al_aqsa_cctv/ui/providers.dart';
import 'package:al_aqsa_cctv/ui/shell/app_shell.dart';
import 'package:al_aqsa_cctv/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump(const Duration(milliseconds: 400));
}

String _text(WidgetTester tester, String key) => (tester.widget(find.byKey(Key(key))) as Text).data!;

void main() {
  testWidgets('deduct 20,000 from a 100,000 month on the dashboard; edit; delete', (tester) async {
    final env = (await tester.runAsync(TestEnv.create))!;
    await tester.runAsync(() async {
      final p = await env.product('Solar Inverter', cost: 50000, price: 150000);
      final sup = await env.supplier();
      await env.app.purchases.create(supplierId: sup.id, date: env.clock.now, lines: [PurchaseLineInput(productId: p.id, qty: q(1), unitCost: rs(50000))]);
      final d = env.app.sales.newDraft().copyWith(items: [env.app.sales.lineFor(env.reload(p.id))]);
      await env.app.sales.complete(d.copyWith(paidAtSale: d.total));
    });
    await tester.binding.setSurfaceSize(const Size(1600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [servicesProvider.overrideWithValue(env.app)],
      child: MaterialApp(theme: AppTheme.build(AppColors.darkPalette), home: const Root()),
    ));
    final c = ProviderScope.containerOf(tester.element(find.byType(Root)));
    c.read(currentUserProvider.notifier).state = env.app.auth.findByUsername('owner');
    await tester.pump();
    c.read(navProvider.notifier).state = NavItem.dashboard;
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byKey(const Key('dash-monthly-profit')), findsOneWidget);
    expect(_text(tester, 'mp-original'), 'Rs 100,000.00');
    expect(_text(tester, 'mp-adjusted'), 'Rs 100,000.00');

    await _tap(tester, find.byKey(const Key('mp-deduct')));
    await tester.enterText(find.byKey(const Key('pd-amount')), '20000');
    await tester.enterText(find.byKey(const Key('pd-reason')), 'Owner drawings');
    await _tap(tester, find.byKey(const Key('pd-save')));
    await _settle(tester);
    expect(env.app.profitDeductions.list().single.amount, rs(20000));
    expect(_text(tester, 'mp-original'), 'Rs 100,000.00');
    expect(_text(tester, 'mp-adjusted'), 'Rs 80,000.00', reason: 'dashboard updates at once');

    // Same entry again -> duplicate warning, Cancel -> nothing saved.
    await _tap(tester, find.byKey(const Key('mp-deduct')));
    await tester.enterText(find.byKey(const Key('pd-amount')), '20000');
    await tester.enterText(find.byKey(const Key('pd-reason')), 'Owner drawings');
    await _tap(tester, find.byKey(const Key('pd-save')));
    await _settle(tester);
    expect(find.text('Possible duplicate'), findsOneWidget);
    await _tap(tester, find.text('Cancel').last);
    await _tap(tester, find.text('Cancel').last);
    expect(env.app.profitDeductions.list().length, 1);

    // History -> edit to 15,000.
    await _tap(tester, find.byKey(const Key('mp-history')));
    expect(find.text('Owner drawings'), findsOneWidget);
    await _tap(tester, find.byTooltip('Edit'));
    await tester.enterText(find.byKey(const Key('pd-amount')), '15000');
    await _tap(tester, find.byKey(const Key('pd-save')));
    await _settle(tester);
    expect(env.app.profitDeductions.list().single.amount, rs(15000));

    // Delete with confirmation.
    await _tap(tester, find.byTooltip('Delete'));
    await _tap(tester, find.byKey(const ValueKey('delete-confirm')));
    await _settle(tester);
    expect(env.app.profitDeductions.list(), isEmpty);
    await _tap(tester, find.text('Close'));
    expect(_text(tester, 'mp-adjusted'), 'Rs 100,000.00');

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(env.dispose);
  });
}
