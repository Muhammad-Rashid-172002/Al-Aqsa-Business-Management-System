import '../../core/errors.dart';
import '../../core/ids.dart';
import '../../core/money.dart';
import '../../data/store/data_store.dart';
import '../models/json_utils.dart';
import '../models/profit_deduction.dart';
import '../models/user.dart';
import 'context.dart';

/// Thrown when a deduction looks like one already saved for the month (same
/// amount and reason). The caller may confirm and save again with
/// `allowDuplicate: true`.
class DuplicateDeductionException extends BusinessException {
  final ProfitDeduction existing;
  DuplicateDeductionException(this.existing)
      : super('A deduction of ${existing.amount.format()} for "${existing.reason}" is already saved for this month (${existing.number}).');
}

/// Manual profit deductions (owner only). Kept in their own box: they never
/// change sales, purchases, expenses, ledgers or stock. Reports subtract
/// them once, after the original net profit.
class ProfitDeductionService {
  final ServiceContext ctx;
  ProfitDeductionService(this.ctx);

  /// Deductions in the period (or in [month]), newest first. Deleted ones only on request.
  List<ProfitDeduction> list({DateTime? from, DateTime? to, DateTime? month, bool includeDeleted = false}) {
    return ctx.all(Boxes.profitDeductions, ProfitDeduction.fromJson).where((d) {
      if (d.deleted && !includeDeleted) return false;
      if (month != null && d.month != DateTime(month.year, month.month)) return false;
      if (from != null && d.date.isBefore(from)) return false;
      if (to != null && d.date.isAfter(to)) return false;
      return true;
    }).toList()
      ..sort((a, b) {
        final c = b.date.compareTo(a.date);
        return c != 0 ? c : b.number.compareTo(a.number);
      });
  }

  ProfitDeduction? byId(String id) {
    final j = ctx.store.read(Boxes.profitDeductions, id);
    return j == null ? null : ProfitDeduction.fromJson(j);
  }

  Money total({DateTime? from, DateTime? to}) => Money.sum(list(from: from, to: to).map((d) => d.amount));
  Money totalForMonth(DateTime month) => Money.sum(list(month: month).map((d) => d.amount));

  static String _key(String reason) => reason.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  void _validate(Money amount, DateTime date, String reason) {
    if (!amount.isPositive) throw const ValidationException('The deduction amount must be more than zero.');
    if (reason.trim().isEmpty) throw const ValidationException('Enter the reason for the deduction.');
    if (date.isAfter(dayEnd(ctx.now()))) throw const ValidationException('The deduction date cannot be in the future.');
  }

  void _checkDuplicate(Money amount, DateTime date, String reason, {String? exceptId}) {
    final k = _key(reason);
    final same = list(month: date).where((d) => d.id != exceptId && d.amount == amount && _key(d.reason) == k).firstOrNull;
    if (same != null) throw DuplicateDeductionException(same);
  }

  Future<ProfitDeduction> create({required Money amount, required DateTime date, required String reason, String notes = '', bool allowDuplicate = false}) async {
    ctx.require(Permission.manageProfitDeductions);
    _validate(amount, date, reason);
    if (!allowDuplicate) _checkDuplicate(amount, date, reason);
    final uow = ctx.uow();
    final now = ctx.now();
    final d = ProfitDeduction(
      id: newId(),
      number: ctx.nextNumber(uow, 'profit_deduction', 'PD', pad: 4),
      date: date,
      amount: amount,
      reason: reason.trim(),
      notes: notes.trim(),
      createdBy: ctx.userId,
      createdAt: now,
      updatedAt: now,
      history: [DeductionChange(now, 'created', amount.format(), ctx.userId)],
    );
    uow.put(Boxes.profitDeductions, d.id, d.toJson());
    ctx.audit(uow, 'create', 'profit_deduction', d.id, '${d.number} ${amount.format()} ${d.reason}');
    await uow.commit();
    return d;
  }

  Future<ProfitDeduction> update(String id, {required Money amount, required DateTime date, required String reason, String notes = '', bool allowDuplicate = false}) async {
    ctx.require(Permission.manageProfitDeductions);
    _validate(amount, date, reason);
    final old = byId(id);
    if (old == null) throw const NotFoundException('Deduction not found.');
    if (old.deleted) throw const BusinessException('This deduction was deleted.');
    final changes = <String>[
      if (old.amount != amount) 'amount ${old.amount.format()} → ${amount.format()}',
      if (old.date != date) 'date changed',
      if (old.reason != reason.trim()) 'reason changed',
      if (old.notes != notes.trim()) 'notes changed',
    ];
    if (changes.isEmpty) return old;
    if (!allowDuplicate) _checkDuplicate(amount, date, reason, exceptId: id);
    final now = ctx.now();
    final d = old.copyWith(
      date: date,
      amount: amount,
      reason: reason.trim(),
      notes: notes.trim(),
      updatedAt: now,
      history: [...old.history, DeductionChange(now, 'edited', changes.join('; '), ctx.userId)],
    );
    final uow = ctx.uow()..put(Boxes.profitDeductions, id, d.toJson());
    ctx.audit(uow, 'update', 'profit_deduction', id, '${d.number}: ${changes.join('; ')}');
    await uow.commit();
    return d;
  }

  /// Marks the deduction deleted (kept with its history; left out of totals).
  Future<void> delete(String id, {String reason = ''}) async {
    ctx.require(Permission.manageProfitDeductions);
    final old = byId(id);
    if (old == null) throw const NotFoundException('Deduction not found.');
    if (old.deleted) return;
    final now = ctx.now();
    final d = old.copyWith(deleted: true, updatedAt: now, history: [...old.history, DeductionChange(now, 'deleted', reason.trim(), ctx.userId)]);
    final uow = ctx.uow()..put(Boxes.profitDeductions, id, d.toJson());
    ctx.audit(uow, 'delete', 'profit_deduction', id, '${d.number} ${d.amount.format()} ${reason.trim()}');
    await uow.commit();
  }
}
