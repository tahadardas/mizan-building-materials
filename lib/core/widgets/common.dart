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

void toast(BuildContext c, String msg, {bool error = false}) {
  final m = ScaffoldMessenger.maybeOf(c);
  m?.hideCurrentSnackBar();
  m?.showSnackBar(
    SnackBar(
      content: Row(
        children: [
          Icon(
            error ? Icons.error_outline : Icons.check_circle_outline,
            color: Colors.white,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg, style: const TextStyle(color: Colors.white)),
          ),
        ],
      ),
      backgroundColor: error ? C.danger : C.success,
      duration: Duration(seconds: error ? 6 : 3),
      behavior: SnackBarBehavior.floating,
      width: 560,
    ),
  );
}

/// Runs [fn] and shows Arabic success/failure message. Returns true on success.
Future<bool> guard(
  BuildContext c,
  Future<void> Function() fn, {
  String? ok,
}) async {
  try {
    await fn();
    if (ok != null && c.mounted) toast(c, ok);
    return true;
  } on AppException catch (e) {
    if (c.mounted) toast(c, e.message, error: true);
  } catch (e) {
    if (c.mounted)
      toast(c, e is Exception || e is Error ? _clean(e) : '$e', error: true);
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
          onPressed: () => Navigator.pop(c, false),
          child: const Text('رجوع'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
      ],
    ),
  );
  return r ?? false;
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
      'wage': 'تسديد أجور',
      'transfer': 'تحويل صناديق',
      'exchange': 'صرافة',
      'capital': 'رأس مال',
      'drawing': 'مسحوبات',
      'adjustment': 'تسوية صندوق',
      'payroll': 'كشف أجور',
      'rental': 'تأجير آلية',
      'equip_exp': 'مصروف آلية',
      'stock_count': 'جرد',
      'voucher': 'سند',
      'invoice': 'فاتورة',
      'opening_cash': 'رصيد افتتاحي صندوق',
      'opening_contact': 'رصيد افتتاحي حساب',
      'opening_stock': 'رصيد افتتاحي مخزون',
    }[t] ??
    t;

String statusLabel(String t) =>
    const {'draft': 'مسودة', 'posted': 'مرحّل', 'cancelled': 'ملغى'}[t] ?? t;
