import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/fields.dart';
import '../sales/invoice_dialog.dart';
import '../sales/invoice_doc.dart';

class _Go {
  _Go(this.ref);
  final String ref;
}

/// kind -> (table, has fiscal_year/number, grouped by doc type)
const _tables = {
  'invoice': ('invoices', true, 'doc_type'),
  'voucher': ('vouchers', true, null),
  'payroll': ('payroll_entries', true, null),
  'rental': ('equipment_rentals', true, null),
  'custody': ('custody_txns', true, null),
  'equip_exp': ('equipment_expenses', false, null),
  'trip': ('equipment_trips', false, null),
};

/// Opens the document behind a row (kind:id) with ◀ [number] ▶ navigation.
/// Returns true when something changed (the caller should refresh).
Future<bool> openDocument(
  BuildContext context,
  WidgetRef wref,
  String ref,
) async {
  var changed = false;
  var cur = ref;
  while (true) {
    final parts = cur.split(':');
    if (parts.length != 2 ||
        int.tryParse(parts[1]) == null ||
        !_tables.containsKey(parts[0])) {
      if (context.mounted)
        toast(context, 'هذه الحركة ليس لها مستند قابل للفتح', error: true);
      return changed;
    }
    final id = int.parse(parts[1]);
    if (!context.mounted) return changed;
    final res = await _show(context, wref, parts[0], id);
    if (res is _Go) {
      cur = res.ref;
      changed = true;
    } else {
      return res == true || changed;
    }
  }
}

Future<int?> _neighbor(WidgetRef w, String kind, int id, int dir) async {
  final t = _tables[kind]!;
  final grp = t.$3 == null
      ? ''
      : ' AND ${t.$3}=(SELECT ${t.$3} FROM ${t.$1} WHERE id=$id)';
  final r = await w.read(servicesProvider).db.q1(
    'SELECT id FROM ${t.$1} WHERE id ${dir > 0 ? '>' : '<'} ?$grp ORDER BY id ${dir > 0 ? 'ASC' : 'DESC'} LIMIT 1',
    [id],
  );
  return r?['id'] as int?;
}

Future<int?> _byNumber(WidgetRef w, String kind, int id, String text) async {
  final t = _tables[kind]!;
  final grp = t.$3 == null
      ? ''
      : ' AND ${t.$3}=(SELECT ${t.$3} FROM ${t.$1} WHERE id=$id)';
  final db = w.read(servicesProvider).db;
  final s = text.trim();
  if (!t.$2) {
    final n = int.tryParse(s);
    if (n == null) return null;
    return (await db.q1('SELECT id FROM ${t.$1} WHERE id=?', [n]))?['id']
        as int?;
  }
  final parts = s.split('-');
  final n = int.tryParse(parts.last);
  if (n == null) return null;
  final y = parts.length > 1 ? int.tryParse(parts.first) : null;
  final r = await db.q1(
    'SELECT id FROM ${t.$1} WHERE number=?${y == null ? '' : ' AND fiscal_year=$y'}$grp ORDER BY fiscal_year DESC LIMIT 1',
    [n],
  );
  return r?['id'] as int?;
}

class _NavBar extends StatelessWidget {
  const _NavBar({
    required this.label,
    required this.onPrev,
    required this.onNext,
    required this.onJump,
  });
  final String label;
  final VoidCallback onPrev, onNext;
  final void Function(String) onJump;
  @override
  Widget build(BuildContext context) {
    final c = TextEditingController(text: label);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton.outlined(
          tooltip: 'السابق',
          onPressed: onPrev,
          icon: const Icon(Icons.arrow_back),
        ),
        gap(8),
        SizedBox(
          width: 130,
          child: TextField(
            controller: c,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'رقم المستند',
            ),
            onSubmitted: onJump,
          ),
        ),
        gap(8),
        IconButton.outlined(
          tooltip: 'التالي',
          onPressed: onNext,
          icon: const Icon(Icons.arrow_forward),
        ),
      ],
    );
  }
}

Future<Object?> _show(
  BuildContext context,
  WidgetRef w,
  String kind,
  int id,
) async {
  final db = w.read(servicesProvider).db;
  final t = _tables[kind]!;
  final h = await db.q1('SELECT * FROM ${t.$1} WHERE id=?', [id]);
  if (h == null || !context.mounted) return null;
  final label = t.$2 ? '${h['fiscal_year']}-${h['number']}' : '$id';

  Widget nav(BuildContext dc) => _NavBar(
    label: label,
    onPrev: () async {
      final n = await _neighbor(w, kind, id, -1);
      if (!dc.mounted) return;
      n == null
          ? toast(dc, 'هذا أول مستند', error: true)
          : Navigator.pop(dc, _Go('$kind:$n'));
    },
    onNext: () async {
      final n = await _neighbor(w, kind, id, 1);
      if (!dc.mounted) return;
      n == null
          ? toast(dc, 'هذا آخر مستند', error: true)
          : Navigator.pop(dc, _Go('$kind:$n'));
    },
    onJump: (s) async {
      final n = await _byNumber(w, kind, id, s);
      if (!dc.mounted) return;
      n == null
          ? toast(dc, 'لا يوجد مستند بهذا الرقم', error: true)
          : Navigator.pop(dc, _Go('$kind:$n'));
    },
  );

  switch (kind) {
    case 'invoice':
      return _invoice(context, w, id, nav);
    case 'voucher':
      return _simple(
        context,
        w,
        nav,
        'سند',
        id,
        'vouchers',
        (sv, r) => sv.treasury.cancel(id, r),
        (r) => r['status'] == 'posted',
      );
    case 'payroll':
      return _simple(
        context,
        w,
        nav,
        'كشف أجور',
        id,
        'payroll_entries',
        (sv, r) => sv.payroll.cancel(id, r),
        (r) => r['status'] == 'posted',
      );
    case 'rental':
      return _simple(
        context,
        w,
        nav,
        'تأجير آلية',
        id,
        'equipment_rentals',
        (sv, r) => sv.equipment.cancelRental(id, r),
        (r) => r['status'] == 'posted',
      );
    case 'equip_exp':
      return _simple(
        context,
        w,
        nav,
        'مصروف آلية',
        id,
        'equipment_expenses',
        (sv, r) => sv.equipment.cancelExpense(id, r),
        (r) => r['status'] == 'posted',
      );
    case 'custody':
      return _simple(
        context,
        w,
        nav,
        'عهدة',
        id,
        'custody_txns',
        (sv, r) => sv.custody.cancel(id, r),
        (r) => r['status'] == 'posted',
      );
    case 'trip':
      return _simple(
        context,
        w,
        nav,
        'نقلة',
        id,
        'equipment_trips',
        (sv, r) => sv.equipment.cancelTrip(id, r),
        (r) => r['stock_state'] != 'cancelled',
      );
  }
  return null;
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

Future<Object?> _invoice(
  BuildContext context,
  WidgetRef wref,
  int id,
  Widget Function(BuildContext) nav,
) async {
  final sv = wref.read(servicesProvider);
  final s = wref.read(sessionProvider)!;
  final h = await sv.db.q1('SELECT * FROM invoices WHERE id=?', [id]);
  if (h == null || !context.mounted) return null;
  final type = h['doc_type'] as String;
  final status = h['status'] as String;
  final isReturn = type.endsWith('_return');
  final module = type.startsWith('sale') ? 'sales' : 'purchases';
  final doc = await invoiceDoc(sv, id);
  if (!context.mounted) return null;
  var changed = false;
  final res = await showDialog<Object?>(
    context: context,
    builder: (dc) => DocPreview(
      doc,
      navBar: nav(dc),
      actions: [
        if (status == 'draft' && s.can('$module:add'))
          FilledButton(
            onPressed: () async {
              if (await guard(
                dc,
                () => sv.trading.postDraft(id),
                ok: 'تم الترحيل',
              )) {
                changed = true;
                if (dc.mounted) Navigator.pop(dc, true);
              }
            },
            child: const Text('ترحيل المسودة'),
          ),
        if (!isReturn && status == 'draft' && s.can('$module:edit'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(dc);
              if (await showInvoiceDialog(context, type, editId: id) == true)
                changed = true;
            },
            child: const Text('تعديل المسودة'),
          ),
        if (!isReturn && status == 'posted' && s.can('$module:edit'))
          FilledButton(
            onPressed: () async {
              Navigator.pop(dc);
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
        if (!isReturn && status == 'posted' && s.can('$module:add'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(dc);
              if (await showInvoiceDialog(
                    context,
                    '${type}_return',
                    originalInvoiceId: id,
                  ) ==
                  true)
                changed = true;
            },
            child: const Text('إنشاء مرتجع'),
          ),
        if (!isReturn && s.can('$module:add'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(dc);
              if (await showInvoiceDialog(context, type, copyId: id) == true)
                changed = true;
            },
            child: const Text('نسخ'),
          ),
        if (status != 'cancelled' && s.can('$module:cancel'))
          OutlinedButton(
            onPressed: () async {
              final why = await _reason(dc, 'إلغاء المستند');
              if (why == null || why.isEmpty || !dc.mounted) return;
              if (await guard(
                dc,
                () => sv.trading.cancel(id, why),
                ok: 'تم الإلغاء',
              )) {
                changed = true;
                if (dc.mounted) Navigator.pop(dc, true);
              }
            },
            child: const Text('إلغاء المستند'),
          ),
      ],
    ),
  );
  if (changed) wref.read(tickProvider.notifier).bump();
  return res is _Go ? res : (changed ? true : null);
}

Future<Object?> _simple(
  BuildContext context,
  WidgetRef wref,
  Widget Function(BuildContext) nav,
  String label,
  int id,
  String table,
  Future<void> Function(dynamic sv, String reason) cancel,
  bool Function(Map<String, Object?> r) canCancel,
) async {
  final sv = wref.read(servicesProvider);
  final r = await sv.db.q1('SELECT * FROM $table WHERE id=?', [id]);
  if (r == null || !context.mounted) return null;
  var changed = false;
  final res = await showDialog<Object?>(
    context: context,
    builder: (dc) => AlertDialog(
      title: Column(
        children: [
          nav(dc),
          gap(6),
          Text(
            '$label رقم ${r['fiscal_year'] != null ? '${r['fiscal_year']}-${r['number']}' : id}',
          ),
        ],
      ),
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
                if (dc.mounted) Navigator.pop(dc, true);
              }
            },
            child: const Text('إلغاء المستند'),
          ),
      ],
    ),
  );
  if (changed) wref.read(tickProvider.notifier).bump();
  return res is _Go ? res : (changed ? true : null);
}
