import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../core/errors.dart';
import '../core/money.dart';
import '../domain/models/json_utils.dart';
import '../domain/models/profit_deduction.dart';
import '../domain/models/user.dart';
import '../domain/services/profit_deduction_service.dart';
import '../domain/services/report_service.dart';
import 'providers.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/forms.dart';

final _df = DateFormat('d MMM yyyy');
final _mf = DateFormat('MMMM yyyy');

DateRange monthRange(DateTime month) => DateRange(DateTime(month.year, month.month), dayEnd(DateTime(month.year, month.month + 1, 0)));

/// Dashboard card: the month's original net profit, the owner's manual
/// deductions and the adjusted profit, with "Deduct Amount" and history.
class MonthlyProfitCard extends ConsumerWidget {
  final DateTime month;
  const MonthlyProfitCard({super.key, required this.month});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = AppTheme.of(context);
    final app = ref.watch(liveServicesProvider);
    final f = app.reports.financials(monthRange(month));
    final count = app.profitDeductions.list(month: month).length;
    final canEdit = app.ctx.can(Permission.manageProfitDeductions);
    Widget row(String label, Money v, {bool bold = false, Color? color, Key? key}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(label, style: TextStyle(color: bold ? c.text : c.textMuted, fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
            Text(v.format(), key: key, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color ?? (v.isNegative ? c.danger : c.text))),
          ]),
        );
    return AppCard(
      key: const Key('dash-monthly-profit'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.savings_outlined, color: c.accent, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text('Monthly Net Profit • ${_mf.format(month)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: c.text))),
        ]),
        const SizedBox(height: 8),
        row('Original net profit', f.netOperatingProfit, key: const Key('mp-original')),
        row('Manual deductions${count > 0 ? ' ($count)' : ''}', -f.manualDeductions, color: f.manualDeductions.isPositive ? c.danger : null, key: const Key('mp-deductions')),
        Divider(color: c.border, height: 12),
        row('Adjusted profit', f.adjustedProfit, bold: true, color: f.adjustedProfit.isNegative ? c.danger : c.accent, key: const Key('mp-adjusted')),
        const SizedBox(height: 4),
        Text('Gross profit + repair profit − expenses, then less manual deductions', style: TextStyle(color: c.textMuted, fontSize: 11)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (canEdit)
            FilledButton.tonalIcon(
              key: const Key('mp-deduct'),
              onPressed: () => showProfitDeductionForm(context, month: month),
              icon: const Icon(Icons.remove_circle_outline, size: 18),
              label: const Text('Deduct Amount'),
            ),
          OutlinedButton.icon(
            key: const Key('mp-history'),
            onPressed: () => showProfitDeductionHistory(context, month: month),
            icon: const Icon(Icons.history, size: 18),
            label: Text('Deductions${count > 0 ? ' ($count)' : ''}'),
          ),
        ]),
      ]),
    );
  }
}

/// Opens the deduction form for [month] (new, or editing [existing]).
Future<void> showProfitDeductionForm(BuildContext context, {required DateTime month, ProfitDeduction? existing}) =>
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => ProfitDeductionDialog(month: existing?.month ?? DateTime(month.year, month.month), existing: existing));

class ProfitDeductionDialog extends ConsumerStatefulWidget {
  final DateTime month;
  final ProfitDeduction? existing;
  const ProfitDeductionDialog({super.key, required this.month, this.existing});
  @override
  ConsumerState<ProfitDeductionDialog> createState() => _ProfitDeductionDialogState();
}

class _ProfitDeductionDialogState extends ConsumerState<ProfitDeductionDialog> {
  late final _amount = TextEditingController(text: widget.existing?.amount.toDecimalString() ?? '');
  late final _reason = TextEditingController(text: widget.existing?.reason ?? '');
  late final _notes = TextEditingController(text: widget.existing?.notes ?? '');
  late DateTime _date;
  bool _busy = false;
  String? _error;

  DateTime get _first => widget.month;
  DateTime get _last {
    final end = DateTime(widget.month.year, widget.month.month + 1, 0);
    final today = dayStart(ref.read(servicesProvider).ctx.now());
    return end.isAfter(today) ? today : end;
  }

  @override
  void initState() {
    super.initState();
    final last = _last;
    _date = widget.existing?.date ?? (last.isBefore(_first) ? _first : last);
  }

  @override
  void dispose() {
    for (final t in [_amount, _reason, _notes]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDate() async {
    final last = _last.isBefore(_first) ? _first : _last;
    final d = await showDatePicker(context: context, firstDate: _first, lastDate: last, initialDate: _date.isAfter(last) ? last : (_date.isBefore(_first) ? _first : _date));
    if (d != null && mounted) setState(() => _date = d);
  }

  Future<void> _save({bool allowDuplicate = false}) async {
    if (_busy) return; // a second click while saving never saves twice
    final amount = Money.tryParse(_amount.text);
    if (amount == null || !amount.isPositive) return setState(() => _error = 'Enter an amount more than zero.');
    setState(() {
      _busy = true;
      _error = null;
    });
    final svc = ref.read(servicesProvider).profitDeductions;
    try {
      if (widget.existing == null) {
        await svc.create(amount: amount, date: _date, reason: _reason.text, notes: _notes.text, allowDuplicate: allowDuplicate);
      } else {
        await svc.update(widget.existing!.id, amount: amount, date: _date, reason: _reason.text, notes: _notes.text, allowDuplicate: allowDuplicate);
      }
      if (!mounted) return;
      Navigator.pop(context);
      showToast(context, widget.existing == null ? 'Deduction of ${amount.format()} saved for ${_mf.format(widget.month)}' : 'Deduction updated');
    } on DuplicateDeductionException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final again = await confirmDialog(context, title: 'Possible duplicate', message: '${e.message}\n\nSave this deduction as well?', confirm: 'Save anyway');
      if (again && mounted) await _save(allowDuplicate: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final edit = widget.existing != null;
    return FormDialog(
      title: edit ? 'Edit deduction ${widget.existing!.number}' : 'Deduct from profit • ${_mf.format(widget.month)}',
      width: 480,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Taken off this month\'s net profit only. Sales, purchases, expenses, ledgers and stock are not changed.', style: TextStyle(color: c.textMuted, fontSize: 12)),
        const SizedBox(height: 12),
        LabeledField('Amount (PKR)', _amount, key: const Key('pd-amount'), autofocus: true, hint: 'e.g. 20000'),
        const SizedBox(height: 10),
        InkWell(
          key: const Key('pd-date'),
          onTap: _pickDate,
          child: InputDecorator(
            decoration: const InputDecoration(labelText: 'Date', suffixIcon: Icon(Icons.calendar_today_outlined, size: 18)),
            child: Text(_df.format(_date)),
          ),
        ),
        const SizedBox(height: 10),
        LabeledField('Reason / Description', _reason, key: const Key('pd-reason')),
        const SizedBox(height: 10),
        LabeledField('Notes (optional)', _notes, key: const Key('pd-notes'), maxLines: 2),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
      ]),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('pd-save'),
          onPressed: _busy ? null : () => _save(),
          child: Text(_busy ? 'Saving…' : (edit ? 'Save changes' : 'Save deduction')),
        ),
      ],
    );
  }
}

/// The month's deductions with edit and delete (owner), and the totals.
Future<void> showProfitDeductionHistory(BuildContext context, {required DateTime month}) =>
    showDialog<void>(context: context, builder: (_) => ProfitDeductionHistory(month: DateTime(month.year, month.month)));

class ProfitDeductionHistory extends ConsumerWidget {
  final DateTime month;
  const ProfitDeductionHistory({super.key, required this.month});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = AppTheme.of(context);
    final app = ref.watch(liveServicesProvider);
    final items = app.profitDeductions.list(month: month);
    final f = app.reports.financials(monthRange(month));
    final canEdit = app.ctx.can(Permission.manageProfitDeductions);
    return FormDialog(
      title: 'Profit deductions • ${_mf.format(month)}',
      width: 640,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InfoRow('Original monthly net profit', f.netOperatingProfit.format()),
        InfoRow('Total manual deductions', f.manualDeductions.format()),
        InfoRow('Adjusted monthly profit', f.adjustedProfit.format(), strong: true),
        const SizedBox(height: 12),
        if (items.isEmpty)
          Padding(padding: const EdgeInsets.all(16), child: Text('No deductions for this month.', textAlign: TextAlign.center, style: TextStyle(color: c.textMuted)))
        else
          for (final d in items)
            Container(
              key: Key('pd-row-${d.id}'),
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${_df.format(d.date)} • ${d.number}', style: TextStyle(color: c.textMuted, fontSize: 12)),
                    Text(d.reason, style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
                    if (d.notes.isNotEmpty) Text(d.notes, style: TextStyle(color: c.textMuted, fontSize: 12)),
                    if (d.history.length > 1) Text('Edited ${d.history.length - 1}×: ${d.history.last.summary}', style: TextStyle(color: c.textMuted, fontSize: 11)),
                  ]),
                ),
                Text(d.amount.format(), style: TextStyle(color: c.danger, fontWeight: FontWeight.w700)),
                if (canEdit) ...[
                  IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined, size: 18), onPressed: () => showProfitDeductionForm(context, month: month, existing: d)),
                  IconButton(
                    tooltip: 'Delete',
                    icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                    onPressed: () async {
                      final reason = await confirmDelete(context,
                          name: 'deduction ${d.number} (${d.amount.format()})', note: 'The profit for ${_mf.format(month)} goes back up by ${d.amount.format()}. The record is kept in history.', askReason: true);
                      if (reason == null || !context.mounted) return;
                      await runAction(context, () => app.profitDeductions.delete(d.id, reason: reason), success: 'Deduction deleted');
                    },
                  ),
                ],
              ]),
            ),
      ]),
      actions: [
        if (canEdit) FilledButton.tonalIcon(onPressed: () => showProfitDeductionForm(context, month: month), icon: const Icon(Icons.add), label: const Text('Deduct Amount')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}
