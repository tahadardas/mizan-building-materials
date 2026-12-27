import '../printing/export_service.dart';
import '../../app/actions.dart';
import 'fields.dart';
import 'windows.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../app/theme.dart';
import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
export '../database/app_database.dart' show DRow;
import '../fixed.dart';

String today() => DateTime.now().toIso8601String().substring(0, 10);
String monthStart() => '${today().substring(0, 8)}01';

/// Money display honouring the currency's decimals (SYP: 0, others: 2).
String fmtMoney(int v, [String? cur]) =>
    Fx.money(v, decimals: cur == 'SYP' ? 0 : 2);

OverlayEntry? _toastEntry;

/// Floating message drawn on the ROOT overlay, so it is always above dialogs.
void toast(BuildContext c, String msg, {bool error = false}) {
  final overlay = Windows.i.toasts ?? Overlay.maybeOf(c, rootOverlay: true);
  if (overlay == null) return;
  _toastEntry?.remove();
  _toastEntry = null;
  late final OverlayEntry entry;
  // an entry may be removed only once: a second time throws, and whoever was
  // showing the next message would never finish
  void dismiss() {
    if (!identical(_toastEntry, entry)) return;
    _toastEntry = null;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (_) => Positioned(
      // under the top bar: a form keeps its save buttons at the bottom
      top: 60,
      left: 0,
      right: 0,
      child: Center(
        child: Material(
          color: Colors.transparent,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 620),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: error ? C.danger : C.success,
              borderRadius: BorderRadius.circular(8),
              boxShadow: const [
                BoxShadow(blurRadius: 12, color: Colors.black38),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  error ? Icons.error_outline : Icons.check_circle_outline,
                  color: Colors.white,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    bidi(msg),
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: dismiss,
                  child: const Icon(Icons.close, color: Colors.white, size: 18),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  _toastEntry = entry;
  overlay.insert(entry);
  Future.delayed(Duration(seconds: error ? 6 : 3), dismiss);
}

/// Screens and dialogs with an action under way.
final _running = <BuildContext>{};

/// Runs [fn] and shows Arabic success/failure message. Returns true on success.
/// A second press from the same place while [fn] is working does nothing.
Future<bool> guard(
  BuildContext c,
  Future<void> Function() fn, {
  String? ok,
}) async {
  if (!_running.add(c)) return false;
  try {
    // never act on a screen that shows a name nobody actually chose
    final pending = Picker.unresolved(c);
    if (pending != null) throw AppException(pending);
    await fn();
    if (ok != null && c.mounted) toast(c, ok);
    return true;
  } on AppException catch (e) {
    if (c.mounted) toast(c, e.message, error: true);
  } catch (e) {
    if (c.mounted)
      toast(c, e is Exception || e is Error ? _clean(e) : '$e', error: true);
  } finally {
    _running.remove(c);
  }
  return false;
}

String _clean(Object e) {
  final s = e.toString();
  if (s.contains('UNIQUE constraint'))
    return 'القيمة مكررة: يوجد سجل بنفس البيانات';
  if (s.contains('FOREIGN KEY')) return 'السجل مرتبط ببيانات أخرى';
  if (s.contains('CHECK constraint')) return 'قيمة غير مسموحة';
  return 'حدث خطأ: $s';
}

Future<bool> confirm(BuildContext c, String msg, {String yes = 'تأكيد'}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (_) => AlertDialog(
      content: Text(msg),
      actions: [
        TextButton(
          style: Act.close.quiet,
          onPressed: () => Navigator.pop(c, false),
          child: const Text('رجوع'),
        ),
        FilledButton(
          style: Act.ofAnswer(yes)?.filled,
          onPressed: () => Navigator.pop(c, true),
          child: Text(yes),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Tells what became of a print job; false when the paper may not be out.
bool announcePrint(BuildContext c, PrintResult r) {
  toast(
    c,
    r.message,
    error: r.status != PrintStatus.success &&
        r.status != PrintStatus.cancelled,
  );
  return r.ok;
}

class Debouncer {
  Debouncer([this.ms = 250]);
  final int ms;
  Timer? _t;
  void call(void Function() f) {
    _t?.cancel();
    _t = Timer(Duration(milliseconds: ms), f);
  }

  void dispose() => _t?.cancel();
}

String qtyTxt(int v) => Fx.qty(v);
String? s(Object? o) => o?.toString();

String docNo(DRow r) => '${r['fiscal_year']}-${r['number']}';

String typeLabel(String t) =>
    const {
      'sale': 'فاتورة مبيعات',
      'purchase': 'فاتورة مشتريات',
      'sale_return': 'مرتجع مبيعات',
      'purchase_return': 'مرتجع مشتريات',
      'receipt': 'سند قبض',
      'payment': 'سند دفع',
      'expense': 'سند مصروف',
      'advance': 'سلفة عامل',
      'advance_return': 'استرداد سلفة',
      'wage': 'تسديد أجور',
      'transfer': 'تحويل صناديق',
      'exchange': 'صرافة',
      'capital': 'رأس مال',
      'drawing': 'مسحوبات',
      'adjustment': 'سند على حساب',
      'payroll': 'كشف أجور',
      'rental': 'تأجير آلية',
      'equip_exp': 'مصروف آلية',
      'stock_count': 'جرد',
      'voucher': 'سند',
      'invoice': 'فاتورة',
      'invoice_v': 'نسخة سابقة من فاتورة',
      'voucher_v': 'نسخة سابقة من سند',
      'opening_cash_v': 'رصيد افتتاحي سابق لصندوق',
      'opening_contact_v': 'رصيد افتتاحي سابق لحساب',
      'opening_stock_v': 'رصيد افتتاحي سابق لمخزون',
      'profit_share_v': 'توزيع أرباح سابق',
      'profit_share': 'توزيع أرباح',
      'custody': 'عهدة موظف',
      'trip': 'نقلة',
      'neg_settle': 'تسوية تكلفة بيع بالسالب',
      'opening': 'رصيد افتتاحي',
      'opening_cash': 'رصيد افتتاحي صندوق',
      'opening_contact': 'رصيد افتتاحي حساب',
      'opening_stock': 'رصيد افتتاحي مخزون',
    }[t] ??
    t;

/// Short document codes for tables, statements and prints: «فا» invoice, «مر»
/// return, «س» voucher; the part after the dash says which one.
String typeCode(String t) =>
    const {
      'sale': 'فا-مب',
      'purchase': 'فا-مش',
      'sale_return': 'مر-مب',
      'purchase_return': 'مر-مش',
      'receipt': 'س-ق',
      'payment': 'س-د',
      'expense': 'س-مص',
      'advance': 'س-سل',
      'wage': 'س-أج',
      'transfer': 'س-تح',
      'exchange': 'س-صر',
      'capital': 'س-رأ',
      'drawing': 'س-سح',
      'adjustment': 'س-حس',
      'payroll': 'ك-أج',
      'rental': 'تأ-آل',
    }[t] ??
    typeLabel(t);

/// A stock movement's document number with the same code: «ش-3» is stored.
String docCode(String no) => no
    .replaceFirst(RegExp('^ش-'), 'فا-مش ')
    .replaceFirst(RegExp('^ب-'), 'فا-مب ')
    .replaceFirst(RegExp('^مب-'), 'مر-مب ')
    .replaceFirst(RegExp('^مش-'), 'مر-مش ');

String statusLabel(String t) =>
    const {'draft': 'مسودة', 'posted': 'مرحّل', 'cancelled': 'ملغى'}[t] ?? t;

/// Simple pager: ◀ page N ▶ (hasMore is known by fetching pageSize+1 rows).
class PageBar extends StatelessWidget {
  const PageBar({
    super.key,
    required this.page,
    required this.hasMore,
    required this.onPage,
  });
  final int page;
  final bool hasMore;
  final void Function(int page) onPage;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'الصفحة السابقة',
          onPressed: page > 0 ? () => onPage(page - 1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
        Text('صفحة ${page + 1}'),
        IconButton(
          tooltip: 'الصفحة التالية',
          onPressed: hasMore ? () => onPage(page + 1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
      ],
    ),
  );
}

/// Keeps hyphenated and signed numbers (2026-125, 2026-02-01, -1,250) in their
/// own order inside Arabic text. For display only; never stored or copied.
String bidi(String t) => t.replaceAllMapped(
  // a hyphen after an Arabic letter ('ش-2026-1') joins words, it is no sign
  RegExp(
    r'(?:(?<![A-Za-z0-9\u0600-\u06FF-])-)?(?<![A-Za-z0-9])\d+(?:[,.]\d+)*(?:[-–]\d+)+'
    r'|(?<![A-Za-z0-9\u0600-\u06FF])-\d+(?:[,.]\d+)*',
  ),
  (m) => '\u2066${m[0]}\u2069',
);

/// Screen-only direction marks never leave the program through the clipboard.
String stripBidi(String t) => t.replaceAll(RegExp('[\u2066-\u2069]'), '');

/// The shared "nothing to show" face: empty, filtered out, not set up or
/// failed, each with its way out.
class StateView extends StatelessWidget {
  const StateView({
    super.key,
    required this.icon,
    required this.title,
    this.detail = '',
    this.action,
    this.onAction,
  });
  final IconData icon;
  final String title, detail;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Card(
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: C.muted),
            gap(),
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
            if (detail.isNotEmpty) ...[
              gap(6),
              Text(
                bidi(detail),
                textAlign: TextAlign.center,
                style: const TextStyle(color: C.muted),
              ),
            ],
            if (action != null) ...[
              gap(14),
              OutlinedButton(onPressed: onAction, child: Text(action!)),
            ],
          ],
        ),
      ),
    ),
  );
}

/// A document's state as a coloured word: cancelled and draft stand out.
class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key, this.size = 12});
  final String status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      'cancelled' => C.danger,
      'draft' => C.warning,
      'posted' || 'active' || 'paid' => C.success,
      _ => C.muted,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(D.radius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          statusLabel(status),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
