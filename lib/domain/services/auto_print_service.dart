import '../../data/store/data_store.dart';
import '../models/documents.dart';
import 'context.dart';
import 'sales_service.dart';

/// Why an automatic receipt was or was not sent.
enum AutoPrintResult { sent, failed, switchOff, notThermal, notNew, alreadyPrinted, busy }

/// Automatic thermal receipt printing after a sale.
///
/// The only way in is [handleCompleted], called by the POS with the sale
/// that [SalesService.complete] has just returned. A receipt is sent only if
/// * the sale was completed in this run of the app moments ago (taken once
///   from [SalesService.takeJustCompleted]: old, edited, reloaded and
///   historical invoices are never there, and turning the switch on prints
///   nothing),
/// * the switch is on at that moment and the receipt format is 58/80 mm
///   (A4 is never printed automatically),
/// * it was never auto-printed before (ids kept in the local database).
/// There is no queue, no retry and no listener: nothing is printed on
/// start-up, on refresh or on rebuild.
class AutoPrintService {
  final ServiceContext ctx;
  final SalesService sales;
  AutoPrintService(this.ctx, this.sales);

  static const _key = 'auto_print_log';
  static const _keep = 2000;
  final _inFlight = <String>{};

  List<String> _printed() => (ctx.store.read(Boxes.settings, _key)?['saleIds'] as List?)?.map((e) => '$e').toList() ?? <String>[];

  /// Sale ids that were sent automatically (newest last).
  List<String> printedSaleIds() => _printed();
  bool wasAutoPrinted(String saleId) => _printed().contains(saleId);

  bool get _thermal => ctx.settings.receiptFormat == 'thermal58' || ctx.settings.receiptFormat == 'thermal80';

  /// Sends [sale]'s receipt through [send] at most once, or not at all (see
  /// the class notes). [send] builds the thermal PDF and gives it to the printer.
  Future<AutoPrintResult> handleCompleted(Sale sale, Future<bool> Function() send) async {
    // Taken first, whatever happens next: the same sale can never qualify again.
    final fresh = sales.takeJustCompleted(sale.id);
    if (!fresh || sale.status != DocStatus.completed) return AutoPrintResult.notNew;
    if (!ctx.settings.autoPrintReceipt) return AutoPrintResult.switchOff;
    if (!_thermal) return AutoPrintResult.notThermal;
    if (_inFlight.contains(sale.id)) return AutoPrintResult.busy;
    final log = _printed();
    if (log.contains(sale.id)) return AutoPrintResult.alreadyPrinted;
    // Recorded before the job is sent: a crash or a slow printer can at worst
    // miss this receipt (reprint it by hand), never print it twice.
    final next = [...log, sale.id];
    final uow = ctx.uow()..put(Boxes.settings, _key, {'saleIds': next.length > _keep ? next.sublist(next.length - _keep) : next, 'updatedAt': ctx.now().toIso8601String()});
    await uow.commit();
    _inFlight.add(sale.id);
    try {
      return await send() ? AutoPrintResult.sent : AutoPrintResult.failed;
    } catch (_) {
      return AutoPrintResult.failed;
    } finally {
      _inFlight.remove(sale.id);
    }
  }
}
