import '../../core/money.dart';
import 'json_utils.dart';

/// One change to a profit deduction (kept with it).
class DeductionChange {
  final DateTime at;
  final String action; // created | edited | deleted
  final String summary;
  final String userId;
  const DeductionChange(this.at, this.action, this.summary, this.userId);
  Map<String, dynamic> toJson() => {'at': at.toIso8601String(), 'action': action, 'summary': summary, 'userId': userId};
  factory DeductionChange.fromJson(Map<String, dynamic> j) => DeductionChange(parseDate(j['at']), s(j['action']), s(j['summary']), s(j['userId']));
}

/// A manual amount the owner takes off a month's net profit (e.g. own
/// drawings, a loss not recorded elsewhere). It belongs to [month] (the
/// profit month the owner chose, any past or current month); [date] is the
/// day it was actually entered, kept separately (a November deduction
/// entered on 5 December has month = Nov 2026, date = 5 Dec 2026). It is NOT an expense and does not touch sales,
/// purchases, ledgers or stock: reports show it on its own line after the
/// original net profit. Deleting keeps the record (marked deleted, with its
/// history) and leaves it out of every total.
class ProfitDeduction {
  final String id;
  final String number;
  final DateTime date; // entry date (when the deduction was recorded)
  final DateTime month; // first day of the profit month it is taken from
  final Money amount;
  final String reason;
  final String notes;
  final bool deleted;
  final String createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<DeductionChange> history;

  ProfitDeduction({
    required this.id,
    required this.number,
    required this.date,
    required DateTime month,
    required this.amount,
    required this.reason,
    this.notes = '',
    this.deleted = false,
    this.createdBy = '',
    required this.createdAt,
    required this.updatedAt,
    this.history = const [],
  }) : month = DateTime(month.year, month.month);

  ProfitDeduction copyWith({DateTime? date, DateTime? month, Money? amount, String? reason, String? notes, bool? deleted, DateTime? updatedAt, List<DeductionChange>? history}) =>
      ProfitDeduction(
        id: id,
        number: number,
        date: date ?? this.date,
        month: month ?? this.month,
        amount: amount ?? this.amount,
        reason: reason ?? this.reason,
        notes: notes ?? this.notes,
        deleted: deleted ?? this.deleted,
        createdBy: createdBy,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        history: history ?? this.history,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        'date': date.toIso8601String(),
        'month': month.toIso8601String(),
        'amount': amount.toJson(),
        'reason': reason,
        'notes': notes,
        'deleted': deleted,
        'createdBy': createdBy,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'history': history.map((e) => e.toJson()).toList(),
      };

  // Records saved before the profit month existed belong to the month of their date.
  factory ProfitDeduction.fromJson(Map<String, dynamic> j) => ProfitDeduction(
        id: s(j['id']),
        number: s(j['number']),
        date: parseDate(j['date']),
        month: j['month'] == null ? parseDate(j['date']) : parseDate(j['month']),
        amount: m(j['amount']),
        reason: s(j['reason']),
        notes: s(j['notes']),
        deleted: b(j['deleted']),
        createdBy: s(j['createdBy']),
        createdAt: parseDate(j['createdAt']),
        updatedAt: parseDate(j['updatedAt']),
        history: mapList(j['history']).map(DeductionChange.fromJson).toList(),
      );
}
