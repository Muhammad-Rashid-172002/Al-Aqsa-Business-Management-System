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
const _monthNames = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

DateRange monthRange(DateTime month) => DateRange(DateTime(month.year, month.month), dayEnd(DateTime(month.year, month.month + 1, 0)));
DateTime _monthOf(DateTime d) => DateTime(d.year, d.month);
const _firstYear = 2020;

/// Month + year selector with previous / next buttons. Never goes past [latest].
class MonthSelector extends StatelessWidget {
  final DateTime value;
  final DateTime latest;
  final ValueChanged<DateTime> onChanged;
  final String keyPrefix;
  const MonthSelector({super.key, required this.value, required this.latest, required this.onChanged, this.keyPrefix = 'ms'});

  @override
  Widget build(BuildContext context) {
    final m = _monthOf(value);
    final last = _monthOf(latest);
    final first = DateTime(_firstYear);
    final years = [for (var y = last.year; y >= _firstYear; y--) y];
    void pick(int year, int month) {
      var d = DateTime(year, month);
      if (d.isAfter(last)) d = last;
      onChanged(d);
    }

    return Row(children: [
      IconButton(
        key: Key('$keyPrefix-prev'),
        tooltip: 'Previous month',
        onPressed: m.isAfter(first) ? () => onChanged(DateTime(m.year, m.month - 1)) : null,
        icon: const Icon(Icons.chevron_left),
      ),
      Expanded(
        flex: 3,
        child: AppDropdown<int>(
          key: Key('$keyPrefix-month'),
          value: m.month,
          decoration: const InputDecoration(labelText: 'Month'),
          items: [
            for (var i = 1; i <= 12; i++)
              if (m.year < last.year || i <= last.month) DropdownMenuItem(value: i, child: Text(_monthNames[i - 1])),
          ],
          onChanged: (v) => v == null ? null : pick(m.year, v),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        flex: 2,
        child: AppDropdown<int>(
          key: Key('$keyPrefix-year'),
          value: m.year,
          decoration: const InputDecoration(labelText: 'Year'),
          items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))],
          onChanged: (v) => v == null ? null : pick(v, m.month),
        ),
      ),
      IconButton(
        key: Key('$keyPrefix-next'),
        tooltip: 'Next month',
        onPressed: m.isBefore(last) ? () => onChanged(DateTime(m.year, m.month + 1)) : null,
        icon: const Icon(Icons.chevron_right),
      ),
    ]);
  }
}

/// Dashboard card: for the chosen month, the original net profit, the
/// owner's manual deductions for that month and the adjusted net profit.
/// Starts on the dashboard period's month; any earlier month can be chosen.
class MonthlyProfitCard extends ConsumerStatefulWidget {
  final DateTime month;
  const MonthlyProfitCard({super.key, required this.month});
  @override
  ConsumerState<MonthlyProfitCard> createState() => _MonthlyProfitCardState();
}

class _MonthlyProfitCardState extends ConsumerState<MonthlyProfitCard> {
  late DateTime _month = _monthOf(widget.month);

  @override
  void didUpdateWidget(MonthlyProfitCard old) {
    super.didUpdateWidget(old);
    if (_monthOf(old.month) != _monthOf(widget.month)) _month = _monthOf(widget.month);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final app = ref.watch(liveServicesProvider);
    final f = app.reports.financials(monthRange(_month));
    final count = app.profitDeductions.list(month: _month).length;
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
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 8, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.savings_outlined, color: c.accent, size: 20),
            const SizedBox(width: 8),
            Text('Monthly Net Profit • ${_mf.format(_month)}', key: const Key('mp-title'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: c.text)),
          ]),
          SizedBox(width: 340, child: MonthSelector(keyPrefix: 'mp', value: _month, latest: app.ctx.now(), onChanged: (m) => setState(() => _month = m))),
        ]),
        const SizedBox(height: 8),
        row('Original net profit', f.netOperatingProfit, key: const Key('mp-original')),
        row('Manual deductions${count > 0 ? ' ($count)' : ''}', -f.manualDeductions, color: f.manualDeductions.isPositive ? c.danger : null, key: const Key('mp-deductions')),
        Divider(color: c.border, height: 12),
        row('Adjusted net profit', f.adjustedProfit, bold: true, color: f.adjustedProfit.isNegative ? c.danger : c.accent, key: const Key('mp-adjusted')),
        const SizedBox(height: 4),
        Text('Gross profit + repair profit − expenses for ${_mf.format(_month)}, then less the deductions assigned to that month',
            style: TextStyle(color: c.textMuted, fontSize: 11)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (canEdit)
            FilledButton.tonalIcon(
              key: const Key('mp-deduct'),
              onPressed: () => showProfitDeductionForm(context, month: _month),
              icon: const Icon(Icons.remove_circle_outline, size: 18),
              label: const Text('Deduct Amount'),
            ),
          OutlinedButton.icon(
            key: const Key('mp-history'),
            onPressed: () => showProfitDeductionHistory(context, month: _month),
            icon: const Icon(Icons.history, size: 18),
            label: Text('Deductions${count > 0 ? ' ($count)' : ''}'),
          ),
        ]),
      ]),
    );
  }
}

/// Opens the deduction form; the profit month starts at [month] (new) or the
/// deduction's own month (editing) and can be changed to any earlier month.
Future<void> showProfitDeductionForm(BuildContext context, {required DateTime month, ProfitDeduction? existing}) =>
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => ProfitDeductionDialog(month: existing?.month ?? _monthOf(month), existing: existing));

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
  late DateTime _date; // entry date
  late DateTime _month; // profit month
  bool _busy = false;
  String? _error;

  DateTime get _now => ref.read(servicesProvider).ctx.now();

  @override
  void initState() {
    super.initState();
    _date = widget.existing?.date ?? _now;
    final latest = _monthOf(_now);
    _month = widget.month.isAfter(latest) ? latest : widget.month;
  }

  @override
  void dispose() {
    for (final t in [_amount, _reason, _notes]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDate() async {
    final last = dayStart(_now);
    final d = await showDatePicker(context: context, firstDate: DateTime(_firstYear), lastDate: last, initialDate: _date.isAfter(last) ? last : _date);
    if (d != null && mounted) {
      // Keep the time of day of the original entry (or now) with the chosen day.
      final t = widget.existing?.date ?? _now;
      setState(() => _date = DateTime(d.year, d.month, d.day, t.hour, t.minute));
    }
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
        await svc.create(amount: amount, date: _date, month: _month, reason: _reason.text, notes: _notes.text, allowDuplicate: allowDuplicate);
      } else {
        await svc.update(widget.existing!.id, amount: amount, date: _date, month: _month, reason: _reason.text, notes: _notes.text, allowDuplicate: allowDuplicate);
      }
      if (!mounted) return;
      Navigator.pop(context);
      showToast(context, widget.existing == null ? 'Deduction of ${amount.format()} saved for ${_mf.format(_month)}' : 'Deduction updated (${_mf.format(_month)})');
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
      title: edit ? 'Edit deduction ${widget.existing!.number}' : 'Deduct from monthly net profit',
      width: 520,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Taken off the chosen month\'s net profit only. Sales, purchases, expenses, stock, supplier and customer records are not changed.',
            style: TextStyle(color: c.textMuted, fontSize: 12)),
        const SizedBox(height: 12),
        LabeledField('Deduction Amount (PKR)', _amount, key: const Key('pd-amount'), autofocus: true, hint: 'e.g. 20000'),
        const SizedBox(height: 10),
        InkWell(
          key: const Key('pd-date'),
          onTap: _pickDate,
          child: InputDecorator(
            decoration: const InputDecoration(labelText: 'Deduction Entry Date', helperText: 'The day this deduction is recorded', suffixIcon: Icon(Icons.calendar_today_outlined, size: 18)),
            child: Text(_df.format(_date)),
          ),
        ),
        const SizedBox(height: 12),
        Text('Apply to Profit Month', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        MonthSelector(keyPrefix: 'pd', value: _month, latest: _now, onChanged: (m) => setState(() => _month = m)),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('Deducted from ${_mf.format(_month)} net profit', key: const Key('pd-month-note'), style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w600)),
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

/// Deductions of a month (any month can be chosen), with edit and delete for
/// the owner, the month's totals, and optionally the deleted ones.
Future<void> showProfitDeductionHistory(BuildContext context, {required DateTime month}) =>
    showDialog<void>(context: context, builder: (_) => ProfitDeductionHistory(month: _monthOf(month)));

class ProfitDeductionHistory extends ConsumerStatefulWidget {
  final DateTime month;
  const ProfitDeductionHistory({super.key, required this.month});
  @override
  ConsumerState<ProfitDeductionHistory> createState() => _ProfitDeductionHistoryState();
}

class _ProfitDeductionHistoryState extends ConsumerState<ProfitDeductionHistory> {
  late DateTime _month = widget.month;
  bool _showDeleted = false;

  void _showChanges(ProfitDeduction d) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('History • ${d.number}'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final h in d.history)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text('${DateFormat('d MMM yyyy, h:mm a').format(h.at)} — ${h.action}${h.summary.isEmpty ? '' : ': ${h.summary}'}'),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final app = ref.watch(liveServicesProvider);
    final items = app.profitDeductions.list(month: _month, includeDeleted: _showDeleted);
    final f = app.reports.financials(monthRange(_month));
    final canEdit = app.ctx.can(Permission.manageProfitDeductions);
    final withDeductions = app.profitDeductions.months();
    return FormDialog(
      title: 'Profit deductions • ${_mf.format(_month)}',
      width: 680,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        MonthSelector(keyPrefix: 'pdh', value: _month, latest: app.ctx.now(), onChanged: (m) => setState(() => _month = m)),
        if (withDeductions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Months with deductions:', style: TextStyle(color: c.textMuted, fontSize: 12)),
              for (final m in withDeductions.take(12))
                ChoiceChip(label: Text(DateFormat('MMM yyyy').format(m)), selected: m == _month, onSelected: (_) => setState(() => _month = m)),
            ]),
          ),
        const SizedBox(height: 10),
        InfoRow('Original monthly net profit', f.netOperatingProfit.format()),
        InfoRow('Total manual deductions', f.manualDeductions.format()),
        InfoRow('Adjusted monthly net profit', f.adjustedProfit.format(), strong: true),
        Row(children: [
          Checkbox(key: const Key('pdh-deleted'), value: _showDeleted, onChanged: (v) => setState(() => _showDeleted = v ?? false)),
          Text('Show deleted deductions', style: TextStyle(color: c.textMuted, fontSize: 12)),
        ]),
        if (items.isEmpty)
          Padding(padding: const EdgeInsets.all(16), child: Text('No deductions for ${_mf.format(_month)}.', textAlign: TextAlign.center, style: TextStyle(color: c.textMuted)))
        else
          for (final d in items)
            Opacity(
              opacity: d.deleted ? 0.55 : 1,
              child: Container(
                key: Key('pd-row-${d.id}'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(10)),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${d.number} • for ${_mf.format(d.month)} • entered ${_df.format(d.date)}${d.deleted ? ' • DELETED' : ''}',
                          style: TextStyle(color: d.deleted ? c.danger : c.textMuted, fontSize: 12)),
                      Text(d.reason, style: TextStyle(color: c.text, fontWeight: FontWeight.w600, decoration: d.deleted ? TextDecoration.lineThrough : null)),
                      if (d.notes.isNotEmpty) Text(d.notes, style: TextStyle(color: c.textMuted, fontSize: 12)),
                      if (d.history.length > 1) Text('Last change: ${d.history.last.action} ${d.history.last.summary}', style: TextStyle(color: c.textMuted, fontSize: 11)),
                    ]),
                  ),
                  Text(d.amount.format(), style: TextStyle(color: c.danger, fontWeight: FontWeight.w700)),
                  IconButton(tooltip: 'Change history', icon: const Icon(Icons.history, size: 18), onPressed: () => _showChanges(d)),
                  if (canEdit && !d.deleted) ...[
                    IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined, size: 18), onPressed: () => showProfitDeductionForm(context, month: _month, existing: d)),
                    IconButton(
                      tooltip: 'Delete',
                      icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                      onPressed: () async {
                        final reason = await confirmDelete(context,
                            name: 'deduction ${d.number} (${d.amount.format()})',
                            note: 'The profit for ${_mf.format(d.month)} goes back up by ${d.amount.format()}. The record is kept in history.',
                            askReason: true);
                        if (reason == null || !context.mounted) return;
                        await runAction(context, () => app.profitDeductions.delete(d.id, reason: reason), success: 'Deduction deleted');
                      },
                    ),
                  ],
                ]),
              ),
            ),
      ]),
      actions: [
        if (canEdit) FilledButton.tonalIcon(onPressed: () => showProfitDeductionForm(context, month: _month), icon: const Icon(Icons.add), label: const Text('Deduct Amount')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}
