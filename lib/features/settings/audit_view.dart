import 'dart:convert';
import 'package:flutter/material.dart';
import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';

const _acts = {
  'create': 'إنشاء',
  'update': 'تعديل',
  'cancel': 'إلغاء',
  'delete': 'حذف',
  'post': 'ترحيل',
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
  'contacts': 'الحسابات',
  'employees': 'العمال',
  'equipment_trip': 'نقلة',
  'equipment_rentals': 'تأجير آلية',
  'equipment_expenses': 'مصروف آلية',
  'custody': 'عهدة',
  'exchange_rates': 'أسعار الصرف',
  'invoices': 'فاتورة',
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
  'center_name': 'اسم المركز',
  'currency_code': 'العملة',
  'amount': 'المبلغ',
  'notes': 'ملاحظات',
};

String _val(Object? v) {
  if (v == true) return 'نعم';
  if (v == false) return 'لا';
  if (v == null) return '—';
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
            '${_keys[e.key] ?? e.key}: ${_val(e.value)}',
      ].join('  •  ');
    }
  } catch (_) {}
  return raw;
}

List<DRow> auditRows(List<DRow> rows) => [
  for (final r in rows)
    {
      ...r,
      'ts_h': '${r['ts']}'.replaceFirst('T', '  ').split('.').first,
      'act_h': _acts['${r['act']}'] ?? '${r['act']}',
      'ent_h': _entities['${r['entity']}'] ?? '${r['entity']}',
      'new_h': humanize(r['new_data'] as String?),
      'old_h': humanize(r['old_data'] as String?),
    },
];

void showAuditDetail(BuildContext context, DRow r) => showDialog(
  context: context,
  builder: (dc) => AlertDialog(
    title: Text('${r['act_h']} — ${r['ent_h']} (${r['entity_id'] ?? ''})'),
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
      TextButton(
        onPressed: () => Navigator.pop(dc),
        child: const Text('إغلاق'),
      ),
    ],
  ),
);
