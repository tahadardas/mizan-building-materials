import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'delete_doc.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/printing/export_service.dart';
import '../../core/fixed.dart';
import '../../core/database/app_database.dart';
import '../../core/permissions/document_access.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/fields.dart';
import '../equipment/equipment_dialogs.dart';
import '../sales/invoice_dialog.dart';
import '../sales/invoice_doc.dart';
import '../treasury/voucher_dialog.dart';

const _labels = {
  'date': 'التاريخ',
  'voucher_type': 'نوع السند',
  'kind': 'النوع',
  'amount': 'المبلغ',
  'labor': 'أجرة اليد',
  'parts': 'ثمن القطع',
  'parts_note': 'القطع المستبدلة',
  'workshop': 'المركز / الميكانيكي',
  'done_by': 'من قام بالصيانة',
  'bill_no': 'فاتورة المركز',
  'currency_code': 'العملة',
  'rate': 'سعر الصرف',
  'description': 'البيان',
  'notes': 'ملاحظات',
  'status': 'الحالة',
  'site': 'الموقع',
  'hours': 'الساعات',
  'hour_rate': 'سعر الساعة',
  'total': 'الإجمالي',
  'discount': 'الحسم',
  'paid': 'المدفوع',
  'remaining': 'المتبقي',
  'quarry': 'المقلع',
  'trips_count': 'عدد النقلات',
  'qty_actual': 'الكمية',
  'trip_cost': 'تكلفة النقلة',
  'driver': 'السائق',
  'liters': 'الليترات',
  'payment': 'طريقة الدفع',
  'debt_currency': 'عملة الدين',
  'debt_amount': 'مبلغ الدين',
  'to_amount': 'المبلغ المستلم',
  'net': 'الصافي',
  'earned': 'المستحق',
  'start_date': 'من',
  'end_date': 'إلى',
  'advance_deducted': 'السلف المخصومة',
};

const _refs = {
  'cashbox_id': ('cashboxes', 'الصندوق'),
  'to_cashbox_id': ('cashboxes', 'الصندوق المستلم'),
  'contact_id': ('contacts', 'الحساب'),
  'employee_id': ('employees', 'الموظف'),
  'equipment_id': ('equipment', 'الآلية'),
  'product_id': ('products', 'المادة'),
  'expense_type_id': ('expense_types', 'نوع المصروف'),
};

const _money = {
  'amount',
  'labor',
  'parts',
  'total',
  'discount',
  'paid',
  'remaining',
  'trip_cost',
  'hour_rate',
  'debt_amount',
  'to_amount',
  'net',
  'earned',
  'advance_deducted',
};
const _qty = {'hours', 'qty_actual', 'liters'};

Future<List<(String, String)>> _readable(
  WidgetRef w,
  Map<String, Object?> r,
) async {
  final db = w.read(servicesProvider).db;
  final out = <(String, String)>[];
  final cur = (r['currency_code'] ?? '');
  for (final e in r.entries) {
    final v = e.value;
    if (v == null || '$v'.isEmpty) continue;
    if ((e.key == 'labor' || e.key == 'parts') && v == 0) continue;
    if (_refs.containsKey(e.key)) {
      final t = _refs[e.key]!;
      final n = await db.q1('SELECT name FROM ${t.$1} WHERE id=?', [v]);
      out.add((t.$2, '${n?['name'] ?? v}'));
    } else if (_labels.containsKey(e.key)) {
      var txt = '$v';
      if (v is int && _money.contains(e.key)) txt = fmtMoney(v, '$cur');
      if (v is int && _qty.contains(e.key)) txt = Fx.qty(v);
      if (e.key == 'rate' && v is int)
        txt = Fx.fmt(v, Fx.rScale, trim: true).replaceAll(',', '');
      if (e.key == 'voucher_type') txt = typeLabel('$v');
      if (e.key == 'status') txt = statusLabel('$v');
      out.add((_labels[e.key]!, txt));
    }
  }
  return out;
}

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
  String ref, {
  // ledger drill-down: open the original form ready to correct, when allowed
  bool edit = false,
}) async {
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
    // a posted voucher opens as the real (editable) voucher form
    final type = parts[0] == 'voucher'
        ? await _editableVoucher(wref, id)
        : null;
    if (!context.mounted) return changed;
    if (edit) {
      final form = await _editForm(wref, parts[0], id);
      if (!context.mounted) return changed;
      if (form != null) {
        final saved = await form(context);
        if (saved == true) wref.read(tickProvider.notifier).bump();
        return saved == true || changed;
      }
    }
    if (type != null) {
      return await showVoucherDialog(context, type, editId: id) == true ||
          changed;
    }
    final res = await _show(context, wref, parts[0], id);
    if (res is _Go) {
      cur = res.ref;
      changed = true;
    } else {
      return res == true || changed;
    }
  }
}

/// The edit form of an invoice, rental or equipment expense the user may
/// change; null = show the viewer (returns, cancelled, no permission).
Future<Future<bool?> Function(BuildContext)?> _editForm(
  WidgetRef w,
  String kind,
  int id,
) async {
  final sv = w.read(servicesProvider);
  final s = sv.session;
  if (s == null) return null;
  if (kind == 'invoice') {
    final h = await sv.db.q1(
      'SELECT doc_type,status FROM invoices WHERE id=?',
      [id],
    );
    final type = h?['doc_type'] as String?;
    if (type == null || type.endsWith('_return')) return null;
    final status = h!['status'];
    if (status == 'cancelled' ||
        !s.can('${type == 'sale' ? 'sales' : 'purchases'}:edit')) {
      return null;
    }
    return (c) =>
        showInvoiceDialog(c, type, editId: id, correct: status == 'posted');
  }
  final rental = kind == 'rental';
  if (!rental && kind != 'equip_exp') return null;
  final r = await sv.db.q1(
    "SELECT 1 FROM ${rental ? 'equipment_rentals' : 'equipment_expenses'} WHERE id=? AND status='posted'",
    [id],
  );
  if (r == null ||
      !s.allows(rental ? 'equipment.rentals' : 'equipment.expenses')) {
    return null;
  }
  return (c) => rental
      ? showRentalDialog(c, editId: id)
      : showEquipExpenseDialog(c, editId: id);
}

/// Voucher type when the current user may edit voucher [id], else null (the
/// read-only viewer is shown: cancelled, closing adjustment or no permission).
Future<String?> _editableVoucher(WidgetRef w, int id) async {
  final sv = w.read(servicesProvider);
  final v = await sv.db.q1(
    "SELECT voucher_type FROM vouchers WHERE id=? AND status='posted' AND id NOT IN (SELECT adjustment_voucher_id FROM cash_closings WHERE status='active' AND adjustment_voucher_id IS NOT NULL)",
    [id],
  );
  final type = v?['voucher_type'] as String?;
  final s = sv.session;
  if (type == null || s == null) return null;
  return s.allows('treasury:cancel') && s.allows('treasury.$type')
      ? type
      : null;
}

/// Where a document stands among its neighbours. An edited document is a new
/// row, so its place comes from what it keeps: its number (or, for vouchers,
/// whose numbers run per type, its date).
String _order(String kind) => switch (kind) {
  'invoice' || 'rental' || 'equip_exp' => 'fiscal_year,number,id',
  'voucher' => 'date,id',
  _ => 'id,id',
};

/// The row an edit leaves behind is under a negative number.
String? _kept(String kind) =>
    _tables[kind]!.$1 == 'equipment_trips' ? null : 'number>0';

String _desc(String order) => order.split(',').map((c) => '$c DESC').join(',');

String _live(String kind) => switch (kind) {
  'trip' => " AND stock_state<>'cancelled'",
  'rental' || 'equip_exp' => " AND status<>'cancelled'",
  _ => '',
};

Future<int?> docNeighborDb(
  AppDatabase db,
  String kind,
  int id,
  int dir, {
  bool live = false,
  Session? session,
}) async {
  final t = _tables[kind]!;
  final grp = t.$3 == null
      ? ''
      : ' AND ${t.$3}=(SELECT ${t.$3} FROM ${t.$1} WHERE id=$id)';
  final vis = DocumentAccessPolicy.navCondition(session, kind);
  final order = _order(kind), kept = _kept(kind);
  final r = await db.q1(
    'SELECT id FROM ${t.$1} WHERE ($order) ${dir > 0 ? '>' : '<'} (SELECT $order FROM ${t.$1} WHERE id=?)$grp${kept == null ? '' : ' AND $kept'}${vis == null ? '' : ' AND $vis'}${live ? _live(kind) : ''} ORDER BY ${dir > 0 ? order : _desc(order)} LIMIT 1',
    [id],
  );
  return r?['id'] as int?;
}

Future<int?> docNeighbor(WidgetRef w, String kind, int id, int dir) =>
    docNeighborDb(
      w.read(servicesProvider).db,
      kind,
      id,
      dir,
      session: w.read(servicesProvider).session,
    );

/// Newest document of [kind] (optionally of one invoice type).
Future<int?> docLastDb(
  AppDatabase db,
  String kind, {
  String? docType,
  bool live = false,
  bool oldest = false,
  Session? session,
}) async {
  final t = _tables[kind]!;
  final vis = DocumentAccessPolicy.navCondition(session, kind);
  final conds = <String>[
    if (docType != null && t.$3 != null) '${t.$3}=?',
    ?vis,
    ?_kept(kind),
  ];
  // numbers run per invoice type: across types only the row order compares
  final order = kind == 'invoice' && docType == null ? 'id' : _order(kind);
  final live0 = live ? _live(kind).replaceFirst(' AND ', '') : '';
  if (live0.isNotEmpty) conds.add(live0);
  final r = await db.q1(
    'SELECT id FROM ${t.$1}${conds.isEmpty ? '' : ' WHERE ${conds.join(' AND ')}'} ORDER BY ${oldest ? order : _desc(order)} LIMIT 1',
    [if (docType != null && t.$3 != null) docType],
  );
  return r?['id'] as int?;
}

Future<int?> docLast(WidgetRef w, String kind, {String? docType}) => docLastDb(
  w.read(servicesProvider).db,
  kind,
  docType: docType,
  session: w.read(servicesProvider).session,
);

/// Oldest visible document (same type, filters and permissions as [docLast]).
Future<int?> docFirst(WidgetRef w, String kind, {String? docType}) => docLastDb(
  w.read(servicesProvider).db,
  kind,
  docType: docType,
  oldest: true,
  session: w.read(servicesProvider).session,
);

/// Ctrl+Home / Ctrl+End must not fire while a text field owns the key.
bool typingNow() =>
    FocusManager.instance.primaryFocus?.context?.widget is EditableText;

Future<int?> docByNumberDb(
  AppDatabase db,
  String kind,
  int id,
  String text, {
  Session? session,
}) async {
  final t = _tables[kind]!;
  final grp = t.$3 == null
      ? ''
      : ' AND ${t.$3}=(SELECT ${t.$3} FROM ${t.$1} WHERE id=$id)';
  final vis = DocumentAccessPolicy.navCondition(session, kind);
  final visAnd = vis == null ? '' : ' AND $vis';
  final s = text.trim();
  if (!t.$2) {
    final n = int.tryParse(s);
    if (n == null) return null;
    return (await db.q1('SELECT id FROM ${t.$1} WHERE id=?$visAnd', [n]))?['id']
        as int?;
  }
  final parts = s.split('-');
  final n = int.tryParse(parts.last);
  if (n == null) return null;
  final y = parts.length > 1 ? int.tryParse(parts.first) : null;
  final r = await db.q1(
    'SELECT id FROM ${t.$1} WHERE number=?${y == null ? '' : ' AND fiscal_year=$y'}$grp$visAnd ORDER BY fiscal_year DESC LIMIT 1',
    [n],
  );
  return r?['id'] as int?;
}

Future<int?> docByNumber(WidgetRef w, String kind, int id, String text) =>
    docByNumberDb(
      w.read(servicesProvider).db,
      kind,
      id,
      text,
      session: w.read(servicesProvider).session,
    );

class DocNavBar extends StatefulWidget {
  const DocNavBar({
    super.key,
    required this.label,
    required this.onPrev,
    required this.onNext,
    required this.onJump,
  });
  final String label;
  final VoidCallback onPrev, onNext;
  final void Function(String) onJump;
  @override
  State<DocNavBar> createState() => _DocNavBarState();
}

class _DocNavBarState extends State<DocNavBar> {
  late final c = TextEditingController(text: widget.label);

  @override
  void didUpdateWidget(DocNavBar old) {
    super.didUpdateWidget(old);
    if (old.label != widget.label) c.text = widget.label;
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton.outlined(
          tooltip: 'السابق',
          onPressed: widget.onPrev,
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
            onSubmitted: widget.onJump,
          ),
        ),
        gap(8),
        IconButton.outlined(
          tooltip: 'التالي',
          onPressed: widget.onNext,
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
  // authorise BEFORE any detail of the document is loaded
  try {
    await DocumentAccessPolicy.ensureView(
      db,
      w.read(servicesProvider).session,
      kind,
      id,
    );
  } on PermissionDenied {
    if (context.mounted)
      toast(context, 'ليست لديك صلاحية عرض هذا المستند', error: true);
    return null;
  }
  final h = await db.q1('SELECT * FROM ${t.$1} WHERE id=?', [id]);
  if (h == null || !context.mounted) return null;
  final label = t.$2 ? '${h['fiscal_year']}-${h['number']}' : '$id';

  Widget nav(BuildContext dc) => DocNavBar(
    label: label,
    onPrev: () async {
      final n = await docNeighbor(w, kind, id, -1);
      if (!dc.mounted) return;
      n == null
          ? toast(dc, 'هذا أول مستند', error: true)
          : Navigator.pop(dc, _Go('$kind:$n'));
    },
    onNext: () async {
      final n = await docNeighbor(w, kind, id, 1);
      if (!dc.mounted) return;
      n == null
          ? toast(dc, 'هذا آخر مستند', error: true)
          : Navigator.pop(dc, _Go('$kind:$n'));
    },
    onJump: (s) async {
      final n = await docByNumber(w, kind, id, s);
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
        TextButton(style: Act.close.quiet, 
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
  // on screen only (never on the printed document), for profit viewers
  var costNote = '';
  if (type.startsWith('sale') && s.can('profit.view')) {
    final st = await sv.profit.costStatus(from: '0000-01-01', to: '9999-12-31');
    final mine = {
      for (final r in await sv.db.q(
        'SELECT product_id FROM invoice_items WHERE invoice_id=?',
        [id],
      ))
        ...?st[r['product_id']],
    };
    if (mine.isNotEmpty) costNote = 'تكلفة هذه الفاتورة ${mine.join('، ')}';
  }
  final deletable = await wref.read(deletePostedProvider.future);
  if (!context.mounted) return null;
  var changed = false;
  final res = await showDialog<Object?>(
    context: context,
    builder: (dc) => DocPreview(
      doc,
      navBar: nav(dc),
      actions: [
        if (costNote.isNotEmpty)
          Text(costNote, style: const TextStyle(color: C.danger)),
        if (status == 'draft' && s.can('$module:add'))
          FilledButton(
            onPressed: () async {
              if (await guard(
                dc,
                () => sv.trading.postDraft(id),
                ok: 'تم الترحيل',
              )) {
                if (!await sv.issues.sealPosted(id) && dc.mounted) {
                  toast(dc, pendingSeal, error: true);
                }
                changed = true;
                if (dc.mounted) Navigator.pop(dc, true);
              }
            },
            child: const Text('ترحيل المسودة'),
          ),
        if (!isReturn && status == 'draft' && s.can('$module:edit'))
          OutlinedButton(style: Act.edit.quiet, 
            onPressed: () async {
              Navigator.pop(dc);
              if (await showInvoiceDialog(context, type, editId: id) == true)
                changed = true;
            },
            child: const Text('تعديل المسودة'),
          ),
        if (!isReturn && status == 'posted' && s.can('$module:edit'))
          FilledButton(style: Act.edit.filled, 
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
            child: const Text('تعديل'),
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
          OutlinedButton(style: Act.delete.quiet, 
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
        if (s.can('$module:cancel') && (status == 'draft' || deletable))
          OutlinedButton.icon(style: Act.delete.quiet, 
            onPressed: () async {
              if (await deleteDocument(
                    dc,
                    wref,
                    'invoice',
                    id,
                    '${h['fiscal_year']}-${h['number']}',
                  ) &&
                  dc.mounted) {
                changed = true;
                Navigator.pop(dc, true);
              }
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('حذف'),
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
  bool Function(Map<String, Object?> r) canCancel, {
  Future<bool?> Function(BuildContext)? edit,
}) async {
  final sv = wref.read(servicesProvider);
  final r = await sv.db.q1('SELECT * FROM $table WHERE id=?', [id]);
  if (r == null || !context.mounted) return null;
  final lines = await _readable(wref, r);
  final deletable = await wref.read(deletePostedProvider.future);
  if (!context.mounted) return null;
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
              for (final e in lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 130,
                        child: Text(
                          e.$1,
                          style: const TextStyle(color: C.muted),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          e.$2,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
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
        if ((deletable || r['voucher_type'] == 'expense') &&
            table == 'vouchers' &&
            (sv.session?.allows('treasury:cancel') ?? false))
          OutlinedButton.icon(style: Act.delete.quiet, 
            onPressed: () async {
              if (await deleteDocument(
                    dc,
                    wref,
                    'voucher',
                    id,
                    '${r['fiscal_year']}-${r['number']}',
                    forGood: r['voucher_type'] == 'expense',
                  ) &&
                  dc.mounted) {
                changed = true;
                Navigator.pop(dc, true);
              }
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('حذف'),
          ),
        if (edit != null && canCancel(r))
          FilledButton.icon(style: Act.edit.filled, 
            onPressed: () async {
              Navigator.pop(dc);
              if (await edit(context) == true) changed = true;
            },
            icon: const Icon(Icons.edit),
            label: const Text('تعديل'),
          ),
      ],
    ),
  );
  if (changed) wref.read(tickProvider.notifier).bump();
  return res is _Go ? res : (changed ? true : null);
}
