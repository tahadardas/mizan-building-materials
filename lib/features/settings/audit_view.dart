import '../../app/actions.dart';
import '../../core/widgets/grid_model.dart' show sqlWords;
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';

const _acts = {
  'create': 'إنشاء',
  'update': 'تعديل',
  'cancel': 'إلغاء',
  'delete': 'حذف',
  'post': 'ترحيل',
  'recost': 'إعادة احتساب تكلفة',
  'rate': 'سعر صرف',
  'password': 'تغيير كلمة المرور',
  'login_failed': 'محاولة دخول فاشلة',
  'role': 'تغيير مجموعة',
  'activate': 'تفعيل',
  'deactivate': 'إيقاف',
  'correct': 'تصحيح',
};

const _entities = {
  'settings': 'الإعدادات',
  'users': 'المستخدمون',
  'user': 'مستخدم',
  'roles': 'مجموعات الصلاحيات',
  'products': 'المواد',
  'contacts': 'الزبائن والموردون',
  'partner': 'شريك',
  'employees': 'العمال',
  'equipment_trip': 'نقلة',
  'profit_share': 'توزيع أرباح',
  'equipment_rental': 'تأجير آلية',
  'equipment_rentals': 'تأجير آلية',
  'account': 'حساب',
  'cash_closing': 'إغلاق يومي',
  'equipment_expenses': 'مصروف آلية',
  'custody': 'عهدة',
  'exchange_rates': 'أسعار الصرف',
  'invoices': 'فاتورة',
  'equipment_expense': 'مصروف آلية',
  'equipment_hours': 'ساعات تشغيل',
  'stock_count': 'جرد',
  'invoice': 'فاتورة',
  'vouchers': 'سند',
  'voucher': 'سند',
  'payroll_entries': 'كشف أجور',
  'payroll': 'كشف أجور',
  'attendance': 'دوام',
  'cashboxes': 'الصناديق',
  'cash_closings': 'إغلاق يومي',
  'periods': 'الفترات',
};

const _keys = {
  'reason': 'السبب',
  'username': 'اسم المستخدم',
  'name': 'الاسم',
  'code': 'الرمز',
  'phone': 'الهاتف',
  'address': 'العنوان',
  'rate': 'السعر',
  'date': 'التاريخ',
  'kind': 'النوع',
  'units': 'الوحدات',
  'total': 'الإجمالي',
  'role_id': 'المجموعة',
  'status': 'الحالة',
  'job_title': 'المسمى الوظيفي',
  'wage': 'الأجر',
  'category_id': 'التصنيف',
  'allow_negative_stock': 'السماح بالبيع بالسالب',
  'strict_limits': 'منع تجاوز الصندوق والدين',
  'allow_credit_sales': 'السماح بالبيع الآجل',
  'allow_below_cost': 'السماح بالبيع تحت الكلفة',
  'allow_future_dates': 'السماح بتاريخ لاحق',
  'allow_closed_day': 'السماح بالتعديل على يوم مغلق',
  'allow_delete_posted': 'السماح بحذف المستند المرحّل',
  'entries': 'القيود',
  'own_freight_cost_from': 'تاريخ تحميل النقل كلفة',
  'own_trip_cost': 'كلفة النقلة',
  'max_discount_percent': 'أقصى خصم %',
  'center_name': 'اسم المركز',
  'currency_code': 'العملة',
  'amount': 'المبلغ',
  'notes': 'ملاحظات',
  'type': 'النوع',
  'no': 'الرقم',
  'net': 'الصافي',
  'diff': 'الفرق',
  'draft': 'مسودة',
  'items': 'عدد البنود',
  'employee': 'رقم العامل',
  'ot': 'ساعات إضافية',
  'late': 'ساعات تأخير',
  'short': 'ساعات ناقصة',
  'note': 'ملاحظة',
  'ref': 'المرجع',
  'acknowledged_open': 'أُقرّ بوجود بنود مفتوحة',
  'neg_products': 'مواد بالسالب',
  'unbilled_receipts': 'استلامات غير مفوترة',
};

/// Stored integers are fixed-point; these say which scale each one has.
const _money = {'amount', 'total', 'net', 'diff', 'wage'};
const _hours = {'ot', 'late', 'short'};

const _words = {
  'full': 'يوم كامل',
  'half': 'نصف يوم',
  'absent': 'غائب',
  'inbound': 'من المقلع إلى المركز',
  'outbound': 'من المركز إلى الزبون',
};

String _val(String key, Object? v) {
  if (v == true) return 'نعم';
  if (v == false) return 'لا';
  if (v == null) return '—';
  if (v is int) {
    if (_money.contains(key)) return Fx.money(v);
    if (_hours.contains(key)) return Fx.qty(v);
    if (key == 'rate') return Fx.fmt(v, Fx.rScale, trim: true);
  }
  if (key == 'type') return typeLabel('$v');
  if (key == 'status') return _words['$v'] ?? statusLabel('$v');
  if (key == 'kind') return _words['$v'] ?? typeLabel('$v');
  return '$v';
}

/// Turns a stored JSON blob into short, readable Arabic text.
String humanize(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  try {
    final j = jsonDecode(raw);
    if (j is Map) {
      return [
        for (final e in j.entries)
          if (e.value != null && '${e.value}'.isNotEmpty)
            '${_keys[e.key] ?? e.key}: ${_val('${e.key}', e.value)}',
      ].join('  •  ');
    }
  } catch (_) {}
  return raw;
}

/// The audit log with the words the table shows, so they are what is searched.
final auditSql =
    "SELECT a.*, u.username, replace(substr(a.ts,1,19),'T','  ') ts_h, "
    "${sqlWords('a.act', _acts)} act_h, ${sqlWords('a.entity', _entities)} ent_h "
    'FROM audit_logs a LEFT JOIN users u ON u.id=a.user_id ORDER BY a.id DESC';

List<DRow> auditRows(List<DRow> rows) => [
  for (final r in rows)
    {
      ...r,
      'ts_h': '${r['ts']}'.replaceFirst('T', '  ').split('.').first,
      'act_h': _acts['${r['act']}'] ?? '${r['act']}',
      'ent_h': _entities['${r['entity']}'] ?? '${r['entity']}',
      // a setting is filed under its internal key, which says nothing here
      if (r['entity'] == 'settings') 'entity_id': '',
      'new_h': humanize(r['new_data'] as String?),
      'old_h': humanize(r['old_data'] as String?),
    },
];

void showAuditDetail(BuildContext context, DRow r) => showDialog(
  context: context,
  builder: (dc) => AlertDialog(
    title: Text(
      '${r['act_h']} — ${r['ent_h']} ${'${r['entity_id'] ?? ''}'.isEmpty ? '' : ' (${r['entity_id']})'}',
    ),
    content: SizedBox(
      width: 520,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('الوقت: ${r['ts_h']}'),
            Text('المستخدم: ${r['username'] ?? '—'}'),
            gap(),
            if ('${r['old_h']}'.isNotEmpty) ...[
              const Text('قبل:', style: TextStyle(fontWeight: FontWeight.w700)),
              Text('${r['old_h']}'.replaceAll('  •  ', '\n')),
              gap(),
            ],
            if ('${r['new_h']}'.isNotEmpty) ...[
              const Text('بعد:', style: TextStyle(fontWeight: FontWeight.w700)),
              Text('${r['new_h']}'.replaceAll('  •  ', '\n')),
            ],
            if ('${r['old_h']}'.isEmpty && '${r['new_h']}'.isEmpty)
              const Text(
                'لا توجد تفاصيل إضافية',
                style: TextStyle(color: C.muted),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(style: Act.close.quiet, 
        onPressed: () => Navigator.pop(dc),
        child: const Text('إغلاق'),
      ),
    ],
  ),
);
