import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/fields.dart';
import '../sales/invoice_dialog.dart';
import '../sales/invoice_doc.dart';

/// Opens the document behind a report row so mistakes can be fixed in place.
/// [ref] has the form `kind:id` (invoice, voucher, payroll, rental, equip_exp,
/// trip). Returns true when something changed (the report should refresh).
Future<bool> openDocument(
  BuildContext context,
  WidgetRef wref,
  String ref,
) async {
  final parts = ref.split(':');
  if (parts.length != 2) return false;
  final id = int.tryParse(parts[1]);
  if (id == null) return false;
  switch (parts[0]) {
    case 'invoice':
      return _invoice(context, wref, id);
    case 'voucher':
      return _simple(
        context,
        wref,
        'سند',
        id,
        'vouchers',
        (sv, r) => sv.treasury.cancel(id, r),
        canCancel: (r) => r['status'] == 'posted',
      );
    case 'payroll':
      return _simple(
        context,
        wref,
        'كشف أجور',
        id,
        'payroll_entries',
        (sv, r) => sv.payroll.cancel(id, r),
        canCancel: (r) => r['status'] == 'posted',
      );
    case 'rental':
      return _simple(
        context,
        wref,
        'تأجير آلية',
        id,
        'equipment_rentals',
        (sv, r) => sv.equipment.cancelRental(id, r),
        canCancel: (r) => r['status'] == 'posted',
      );
    case 'equip_exp':
      return _simple(
        context,
        wref,
        'مصروف آلية',
        id,
        'equipment_expenses',
        (sv, r) => sv.equipment.cancelExpense(id, r),
        canCancel: (r) => r['status'] == 'posted',
      );
    case 'trip':
      return _simple(
        context,
        wref,
        'نقلة',
        id,
        'equipment_trips',
        (sv, r) => sv.equipment.cancelTrip(id, r),
        canCancel: (r) => r['stock_state'] != 'cancelled',
      );
  }
  toast(context, 'هذه الحركة ليس لها مستند قابل للفتح', error: true);
  return false;
}

Future<String?> _reason(BuildContext c, String title) {
  final t = TextEditingController();
  return showDialog<String>(
    context: c,
    builder: (dc) => AlertDialog(
      title: Text(title),
      content: TF(t, 'السبب (إلزامي)'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dc),
          child: const Text('رجوع'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dc, t.text.trim()),
          child: const Text('تأكيد'),
        ),
      ],
    ),
  );
}

Future<bool> _invoice(BuildContext context, WidgetRef wref, int id) async {
  final sv = wref.read(servicesProvider);
  final s = wref.read(sessionProvider)!;
  final h = await sv.db.q1('SELECT * FROM invoices WHERE id=?', [id]);
  if (h == null || !context.mounted) return false;
  final type = h['doc_type'] as String;
  final status = h['status'] as String;
  final isReturn = type.endsWith('_return');
  final module = type.startsWith('sale') ? 'sales' : 'purchases';
  final doc = await invoiceDoc(sv, id);
  if (!context.mounted) return false;
  var changed = false;
  await showDocPreview(
    context,
    doc,
    actions: [
      if (!isReturn && status == 'draft' && s.can('$module:edit'))
        OutlinedButton(
          onPressed: () async {
            Navigator.pop(context);
            if (await showInvoiceDialog(context, type, editId: id) == true)
              changed = true;
          },
          child: const Text('تعديل المسودة'),
        ),
      if (!isReturn && status == 'posted' && s.can('$module:edit'))
        FilledButton(
          onPressed: () async {
            Navigator.pop(context);
            if (await showInvoiceDialog(
                  context,
                  type,
                  editId: id,
                  correct: true,
                ) ==
                true)
              changed = true;
          },
          child: const Text('تصحيح'),
        ),
      if (status != 'cancelled' && s.can('$module:cancel'))
        OutlinedButton(
          onPressed: () async {
            final why = await _reason(context, 'إلغاء المستند');
            if (why == null || why.isEmpty || !context.mounted) return;
            if (await guard(
              context,
              () => sv.trading.cancel(id, why),
              ok: 'تم الإلغاء',
            )) {
              changed = true;
              if (context.mounted) Navigator.pop(context);
            }
          },
          child: const Text('إلغاء المستند'),
        ),
    ],
  );
  if (changed) wref.read(tickProvider.notifier).bump();
  return changed;
}

Future<bool> _simple(
  BuildContext context,
  WidgetRef wref,
  String label,
  int id,
  String table,
  Future<void> Function(dynamic sv, String reason) cancel, {
  required bool Function(Map<String, Object?> r) canCancel,
}) async {
  final sv = wref.read(servicesProvider);
  final r = await sv.db.q1('SELECT * FROM $table WHERE id=?', [id]);
  if (r == null || !context.mounted) return false;
  var changed = false;
  await showDialog(
    context: context,
    builder: (dc) => AlertDialog(
      title: Text('$label رقم $id'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final e in r.entries)
                if (e.value != null && '${e.value}'.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('${e.key}: ${e.value}'),
                  ),
              gap(),
              const Text(
                'للتصحيح: ألغِ هذا المستند (يُعكس أثره بقيد موثّق) ثم أنشئ المستند الصحيح.',
                style: TextStyle(color: C.muted, fontSize: 12),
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
        if (canCancel(r))
          FilledButton(
            onPressed: () async {
              final why = await _reason(dc, 'إلغاء $label');
              if (why == null || why.isEmpty || !dc.mounted) return;
              if (await guard(dc, () => cancel(sv, why), ok: 'تم الإلغاء')) {
                changed = true;
                if (dc.mounted) Navigator.pop(dc);
              }
            },
            child: const Text('إلغاء المستند'),
          ),
      ],
    ),
  );
  if (changed) wref.read(tickProvider.notifier).bump();
  return changed;
}
