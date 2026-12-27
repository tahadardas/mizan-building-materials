import 'dart:async';
import '../../app/actions.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/commands.dart';
import '../../core/widgets/unsaved.dart';
import 'package:flutter/material.dart';
import '../../core/permissions/permissions.dart';
import '../../core/permissions/document_access.dart';
import '../../core/accounting/inventory_service.dart';
import 'package:flutter/services.dart';
import '../reports/doc_opener.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/trading_service.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/fixed.dart';
import '../../core/accounting/equipment_service.dart';
import '../../core/accounting/templates.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/windows.dart';
import 'invoice_doc.dart';
import '../../core/accounting/invoice_calc.dart';
import '../../core/widgets/grid_model.dart' show fold, shownNumber;

part 'invoice_footer.dart';
part 'invoice_lines.dart';
part 'invoice_transport.dart';

/// New invoice form (sale / purchase / returns). Existing documents open in view mode.
Future<bool?> showInvoiceDialog(
  BuildContext c,
  String docType, {
  int? originalInvoiceId,
  int? viewId,
  int? editId,
  bool correct = false,
  int? copyId,
  String? date,
  InvoiceKeep? keep,
  // a saved pattern to start from, by name
  String? pattern,
}) async {
  // an existing document is authorised before any of its data is loaded
  for (final existing in [viewId, editId, copyId, originalInvoiceId]) {
    if (existing == null) continue;
    final sv = ProviderScope.containerOf(c).read(servicesProvider);
    try {
      await DocumentAccessPolicy.ensureView(
        sv.db,
        sv.session,
        'invoice',
        existing,
      );
    } on PermissionDenied {
      if (c.mounted) toast(c, 'ليست لديك صلاحية عرض هذا المستند', error: true);
      return null;
    }
  }
  if (!c.mounted) return null;
  final saved = editId ?? viewId;
  return Windows.i.open<bool>(
    c,
    title: editId != null ? 'تعديل ${typeLabel(docType)}' : typeLabel(docType),
    key: saved == null ? null : 'invoice:$saved',
    size: const Size(1150, 800),
    builder: (_) => InvoiceDialog(
      docType,
      originalInvoiceId: originalInvoiceId,
      viewId: viewId,
      editId: editId,
      correct: correct,
      copyId: copyId,
      date: date,
      keep: keep,
      pattern: pattern,
    ),
  );
}

/// What the next invoice of a "save and new" run starts with.
typedef InvoiceKeep = ({String currency, String rate, int? box});

class _Line {
  _Line({
    this.productId,
    this.unitId,
    String qty = '',
    String price = '',
    this.originalItemId,
    this.maxQty,
  }) : qty = TextEditingController(text: qty),
       price = TextEditingController(text: price);
  int? productId, unitId, originalItemId;
  int? maxQty;
  final TextEditingController qty, price;
  List<Opt> units = [];
  Map<int, int> factors = {};
  int? stockBase, stockValue; // on hand, and what it cost in the base currency
  String baseUnit = '';
  ({int lt, int disc})? ret; // what a return line will post
  /// Late answers of an older product/unit/currency choice are ignored.
  int gen = 0;

  /// The user typed this price: a price list never overwrites it.
  bool manualPrice = false;

  /// 'wholesale' or 'retail' when the price list gave it; null otherwise.
  String? source;

  /// The price came with a saved document: it stays unless repriced on purpose.
  bool kept = false;
  void newPrice() {
    manualPrice = false;
    kept = false;
    source = null;
  }
  final focus = FocusNode(), qtyFocus = FocusNode(), priceFocus = FocusNode();

  void dispose() {
    focus.dispose();
    qtyFocus.dispose();
    priceFocus.dispose();
    qty.dispose();
    price.dispose();
  }
}

/// The dialog's content never gets so short that the lines vanish: below that
/// height (a small screen at 125-150% scaling) it scrolls as a whole.
class _Fit extends StatelessWidget {
  const _Fit({required this.child, required this.footer});
  final Widget child, footer;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Flexible(
        child: LayoutBuilder(
          builder: (_, box) {
            const min = 415.0;
            final body = Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: child,
            );
            if (box.maxHeight >= min) return body;
            return SingleChildScrollView(
              child: SizedBox(height: min, child: body),
            );
          },
        ),
      ),
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: footer),
    ],
  );
}

class _LineMark extends StatelessWidget {
  const _LineMark(this.index, {super.key, required this.child});
  final int index;
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

class InvoiceDialog extends ConsumerStatefulWidget {
  const InvoiceDialog(
    this.docType, {
    super.key,
    this.originalInvoiceId,
    this.viewId,
    this.editId,
    this.correct = false,
    this.copyId,
    this.date,
    this.keep,
    this.pattern,
  });
  final String docType;

  /// Carried over by "save and new".
  final String? date;
  final InvoiceKeep? keep;
  final String? pattern;
  final int? originalInvoiceId, viewId, editId, copyId;

  /// true: editing a POSTED document (cancel + re-post through correctPosted).
  final bool correct;
  @override
  ConsumerState<InvoiceDialog> createState() => _S();
}

class _S extends ConsumerState<InvoiceDialog> with Unsaved<InvoiceDialog> {
  /// The transport section stays as the user left it.
  static bool transportOpen = true;

  void _update(VoidCallback change) => setState(change);

  /// The amounts changed: only what shows a figure is rebuilt, not the whole
  /// invoice, so typing stays quick on a long one.
  final _figures = ValueNotifier<int>(0);
  void _refigure() => _figures.value++;
  Widget _figured(Widget Function() build) => ValueListenableBuilder<int>(
    valueListenable: _figures,
    builder: (_, _, _) => build(),
  );

  @override
  void dispose() {
    _figures.dispose();
    _linesScroll.dispose();
    for (final l in lines) {
      l.dispose();
    }
    super.dispose();
  }

  final date = TextEditingController(text: today()),
      rate = TextEditingController(text: '1'),
      suppRef = TextEditingController(),
      discount = TextEditingController(),
      transport = TextEditingController(),
      paid = TextEditingController(),
      notes = TextEditingController(),
      freightPaid = TextEditingController(),
      driverTrips = TextEditingController(text: '1'),
      driverRate = TextEditingController(),
      driverArea = TextEditingController();
  List<DRow> areas = []; // last pay of each area driven to before
  String? driverCur;
  List<Opt> drivers = [];
  int? driverId;
  // paid by the trip; any other worker's trips are only counted
  bool driverByTrip = false;
  String? cardCurrency;
  int cardRate = 0;
  final key = 'inv-${DateTime.now().microsecondsSinceEpoch}';
  List<Opt> products = [], contacts = [], boxes = [], equips = [];
  List<DRow> currencies = [];
  String cur = 'USD',
      base = 'USD',
      transportMode = 'none',
      freightMode = 'none',
      alloc = 'value';
  int? contactId, boxId, carrierId, equipId;
  List<int> tripIds = [];
  Map<int, int> tripQty = {}; // billed base quantity per selected trip
  bool wholesale = false, loading = true, busy = false;
  List<Map<String, Object?>> templates = [];
  bool patternCash = false; // a cash pattern pays the whole total
  final lines = <_Line>[];
  DRow? original;

  bool get isSale => widget.docType.startsWith('sale');
  bool get isReturn => widget.docType.endsWith('return');
  String get module => isSale ? 'sales' : 'purchases';
  int get dec =>
      (currencies.where((c) => c['code'] == cur).firstOrNull?['decimals']
          as int?) ??
      2;

  @override
  void initState() {
    super.initState();
    if (widget.date != null) date.text = widget.date!;
    _init().catchError((Object e) {
      if (!mounted) return;
      toast(context, 'تعذّر فتح النافذة: $e', error: true);
      Navigator.pop(context);
    });
  }

  Future<void> _init() async {
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    base = await sv.accounting.baseCurrency();
    currencies = await db.q(
      'SELECT * FROM currencies WHERE active=1 ORDER BY is_base DESC',
    );
    cur = base;
    products =
        (await db.q(
              'SELECT p.id,p.name,p.code,p.barcode FROM products p WHERE p.active=1 ORDER BY p.name',
            ))
            .map(
              (r) => Opt(
                r['id']!,
                '${r['name']}  (${r['code']})',
                null,
                '${r['barcode'] ?? ''}',
              ),
            )
            .toList();
    contacts =
        (await db.q(
              'SELECT id,name,code,phone,currency_code FROM contacts WHERE active=1 AND ${isSale ? 'is_customer=1' : 'is_supplier=1'} ORDER BY name',
            ))
            .map(
              (r) => Opt(
                r['id']!,
                '${r['name']}',
                r['currency_code'],
                '${r['code']} ${r['phone'] ?? ''}',
              ),
            )
            .toList();
    if (!isReturn) {
      templates = [
        for (final t in await _tpl.list())
          if (t['type'] == widget.docType) t,
      ];
    }
    boxes = (await db.q(
      'SELECT id,name,currency_code FROM cashboxes WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}', r['currency_code'])).toList();
    equips = (await db.q(
      'SELECT id,name FROM equipment WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    if (!isSale) {
      final all = (await db.q(
        'SELECT id,name FROM contacts WHERE active=1 ORDER BY name',
      )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
      carriers = all;
      await _loadDrivers();
    }
    if (isReturn && widget.originalInvoiceId != null)
      await _loadOriginal(widget.originalInvoiceId!);
    final srcId = widget.editId ?? widget.copyId;
    if (srcId != null && !isReturn)
      await _loadForEdit(srcId, copy: widget.editId == null);
    final keep = widget.keep;
    final kept =
        srcId == null &&
        !isReturn &&
        keep != null &&
        currencies.any((c) => c['code'] == keep.currency);
    if (kept) {
      cur = keep.currency;
      rate.text = keep.rate;
      if (boxes.any((b) => b.id == keep.box)) boxId = keep.box;
    }
    await _onCur(cur, keepRate: srcId != null || kept);
    if (!isReturn && lines.isEmpty) lines.add(_Line());
    if (widget.correct && widget.editId != null) {
      for (final r in await db.q(
        'SELECT product_id, SUM(qty_base) q FROM invoice_items WHERE invoice_id=? GROUP BY product_id',
        [widget.editId],
      )) {
        originalQty[r['product_id'] as int] = r['q'] as int;
      }
      for (final r in await db.q(
        "SELECT g.product_id, SUM(b.qty) q FROM receipt_billings b JOIN goods_receipts g ON g.id=b.receipt_id WHERE b.invoice_id=? AND b.status='active' GROUP BY g.product_id",
        [widget.editId],
      )) {
        final pid = r['product_id'] as int;
        originalQty[pid] = (originalQty[pid] ?? 0) - (r['q'] as int);
      }
    }
    for (final l in lines) {
      await _loadStock(l);
    }
    await _loadParty();
    await _loadReceived();
    markClean();
    if (mounted) setState(() => loading = false);
    for (final t in templates) {
      if (mounted && t['name'] == widget.pattern) await _useTemplate(t);
    }
    // a new invoice starts in its first field (autofocus loses to the dialog's
    // own key scope, which grabbed it while loading)
    if (srcId == null && !isReturn) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && lines.isNotEmpty) lines.first.focus.requestFocus();
      });
    }
  }

  List<Opt> carriers = [];

  Future<void> _loadDrivers() async {
    drivers =
        (await ref
                .read(servicesProvider)
                .db
                .q(
                  'SELECT id,name FROM employees WHERE active=1 ORDER BY name',
                ))
            .map((r) => Opt(r['id']!, '${r['name']}'))
            .toList();
    areas = await ref
        .read(servicesProvider)
        .db
        .q(
          "SELECT driver_area a,driver_rate r,COALESCE(driver_currency,currency_code) c FROM invoices WHERE id IN (SELECT MAX(id) FROM invoices WHERE status='posted' AND driver_area IS NOT NULL AND driver_rate>0 GROUP BY driver_area) ORDER BY id DESC LIMIT 8",
        );
  }

  /// The truck's usual driver and what they were paid last time.
  Future<void> _onTruck(int? id) async {
    setState(() => equipId = id);
    if (id == null || driverId != null) return;
    final e = await ref.read(servicesProvider).db.q1(
      'SELECT driver FROM equipment WHERE id=?',
      [id],
    );
    final name = '${e?['driver'] ?? ''}'.trim();
    final d = drivers.where((o) => o.label.trim() == name).firstOrNull;
    if (d != null && mounted) await _onDriver(d.id as int);
  }

  static String _plain(int v) =>
      Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');

  Future<void> _onDriver(int? id) async {
    setState(() {
      driverId = id;
      driverByTrip = false;
      driverCur = null;
      driverRate.clear();
    });
    await _driverCard(id);
    if (!mounted || driverId != id || id == null) return;
    driverCur = cardCurrency;
    if (driverByTrip) {
      // the area's last pay wins over the card's usual one
      final known = areas.where((a) => a['a'] == driverArea.text.trim());
      if (known.isNotEmpty) {
        _useArea(known.first);
      } else if (cardRate > 0) {
        driverRate.text = _plain(cardRate);
      }
    }
    setState(() {});
  }

  void _useArea(DRow a) {
    driverArea.text = a['a'] as String;
    driverCur = a['c'] as String;
    driverRate.text = _plain(a['r'] as int);
    setState(() {});
  }

  void _onArea(String typed) {
    final known = areas.where((a) => a['a'] == typed.trim());
    if (known.isNotEmpty) {
      driverCur = known.first['c'] as String;
      driverRate.text = _plain(known.first['r'] as int);
    }
    setState(() {});
  }

  Future<void> _driverCard(int? id) async {
    if (id == null) return;
    final e = await ref.read(servicesProvider).db.q1(
      'SELECT pay_mode,trip_rate,currency_code FROM employees WHERE id=?',
      [id],
    );
    if (e == null) return;
    driverByTrip = e['pay_mode'] == 'trip';
    cardCurrency = e['currency_code'] as String;
    cardRate = e['trip_rate'] as int;
  }

  /// A driver who has no worker card yet is added by name alone.
  Future<void> _newDriver() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('سائق جديد'),
        content: TF(name, 'اسم السائق', autofocus: true),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: Act.add.filled,
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || name.text.trim().isEmpty) return;
    try {
      final id = await ref
          .read(servicesProvider)
          .master
          .save('employees', 'employees', null, {
            'name': name.text.trim(),
            'job_title': 'سائق',
            'currency_code': cur,
            'pay_mode': 'trip',
          });
      await _loadDrivers();
      if (mounted) await _onDriver(id);
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    }
  }

  /// Base quantities of the posted document being corrected, per product.
  final originalQty = <int, int>{};

  /// Per product, quantity of the selected trips that is already in stock.
  Map<int, int> received = {};

  Future<void> _loadReceived() async {
    final r = widget.docType == 'purchase' && freightMode == 'own'
        ? await ref.read(servicesProvider).goods.alreadyReceived({
            for (final t in tripIds) t: tripQty[t],
          }, correcting: widget.correct ? widget.editId : null)
        : <int, int>{};
    if (mounted) setState(() => received = r);
  }

  /// The party's balances before this document.
  int receivable = 0, payable = 0;

  /// The same balances as they stood on the invoice's date.
  int receivableAt = 0, payableAt = 0;
  bool partyReady = false;

  /// The form as loaded, to ask before throwing away typed work.

  Future<void> _loadStock(_Line l) async {
    final pid = l.productId;
    if (pid == null) return;
    final sv = ref.read(servicesProvider);
    l.factors = {
      for (final r in await sv.db.q(
        'SELECT unit_id, factor FROM product_units WHERE product_id=?',
        [pid],
      ))
        r['unit_id'] as int: r['factor'] as int,
    };
    final stock = await sv.inventory.balance(pid);
    l.stockBase = stock.qty;
    l.stockValue = stock.value;
    final u = await sv.db.q1(
      'SELECT u.name FROM products p JOIN units u ON u.id=p.base_unit_id WHERE p.id=?',
      [pid],
    );
    l.baseUnit = '${u?['name'] ?? ''}';
  }

  int _partyGen = 0;

  Future<void> _loadParty() async {
    final gen = ++_partyGen;
    final cid = contactId, c = cur, day = date.text.trim();
    // the figures of another party, currency or day are never left showing
    if (mounted) setState(() => partyReady = false);
    var r = 0, p = 0, rAt = 0, pAt = 0;
    if (cid != null) {
      for (final row in await ref.read(servicesProvider).db.q(
        "SELECT a.code, SUM(l.debit_orig-l.credit_orig) v, COALESCE(SUM(CASE WHEN e.date<=? THEN l.debit_orig-l.credit_orig END),0) at FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE l.contact_id=? AND l.currency_code=? AND a.code IN ('1200','2100') AND NOT (e.source_type='invoice' AND e.source_id=?) GROUP BY a.code",
        [day, cid, c, widget.correct ? widget.editId : -1],
      )) {
        if (row['code'] == '1200') {
          r = row['v'] as int;
          rAt = row['at'] as int;
        }
        if (row['code'] == '2100') {
          p = -(row['v'] as int);
          pAt = -(row['at'] as int);
        }
      }
    }
    // a slower answer for an earlier choice is dropped
    if (mounted && gen == _partyGen) {
      setState(() {
        receivable = r;
        payable = p;
        receivableAt = rAt;
        payableAt = pAt;
        partyReady = true;
      });
    }
  }

  int _qtyBase(_Line l) {
    final f = l.factors[l.unitId];
    return f == null ? 0 : InventoryService.convert(qtyOf(l.qty), f);
  }

  /// Stock of the line's product after saving, over all its lines.
  int _expected(_Line l) => expectedStock(
    docType: widget.docType,
    current: l.stockBase ?? 0,
    original: originalQty[l.productId] ?? 0,
    alreadyReceived: freightMode == 'own' ? received[l.productId] ?? 0 : 0,
    lineQtyBase: [
      for (final x in lines)
        if (x.productId == l.productId) _qtyBase(x),
    ],
  );

  (String, bool)? _stockNote(_Line l) {
    final now = l.stockBase;
    if (now == null || l.productId == null) return null;
    final after = _expected(l);
    return (
      'المتوفر ${Fx.qty(now)} • المتوقع بعد الحفظ ${Fx.qty(after)} ${l.baseUnit}'
          '${after < 0 ? ' (سالب)' : ''}',
      after < 0,
    );
  }

  Future<void> _previewReturn(_Line l) async {
    if (!isReturn || l.originalItemId == null) return;
    try {
      l.ret = await ref
          .read(servicesProvider)
          .trading
          .returnPreview(l.originalItemId!, qtyOf(l.qty), dec);
    } catch (_) {
      l.ret = null; // over the returnable quantity: posting will say so
    }
    if (mounted) setState(() {});
  }

  @override
  bool get saving => busy;

  @override
  String snapshot() => [
    contactId,
    date.text,
    cur,
    rate.text,
    boxId,
    discount.text,
    transportMode,
    transport.text,
    paid.text,
    notes.text,
    suppRef.text,
    wholesale,
    patternCash,
    freightMode,
    freightPaid.text,
    carrierId,
    equipId,
    driverId,
    driverTrips.text,
    driverRate.text,
    driverArea.text,
    driverCur,
    alloc,
    tripIds,
    tripQty,
    for (final l in lines)
      '${l.productId}:${l.unitId}:${l.qty.text}:${l.price.text}',
  ].join('|');

  final _linesScroll = ScrollController();

  /// Focuses [node] of line [i]. A long list does not build far rows, so it is
  /// scrolled there first.
  void _focusLine(int i, FocusNode node, [int tries = 3]) {
    if (!mounted) return;
    if (node.context?.mounted == true) {
      node.requestFocus();
      return;
    }
    if (!_linesScroll.hasClients || tries == 0) return;
    final p = _linesScroll.position;
    _linesScroll.jumpTo(
      i >= lines.length - 1
          ? p.maxScrollExtent
          : (p.maxScrollExtent * i / lines.length).clamp(0, p.maxScrollExtent),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _focusLine(i, node, tries - 1),
    );
  }

  void _addLine() {
    // never pile up empty lines
    if (lines.isNotEmpty && lines.last.productId == null) {
      _focusLine(lines.length - 1, lines.last.focus);
      return;
    }
    final l = _Line();
    setState(() => lines.add(l));
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _focusLine(lines.length - 1, l.focus),
    );
  }

  void _removeLine(int i) {
    if (isReturn || lines.length < 2) return;
    final l = lines.removeAt(i);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => l.dispose());
  }

  void _removeFocusedLine() {
    final f = FocusManager.instance.primaryFocus?.context;
    final i = f?.findAncestorWidgetOfExactType<_LineMark>()?.index;
    if (i != null && i < lines.length) _removeLine(i);
  }

  /// Historical FX: when the date changes, use the rate in force that day.
  Future<void> _onDate() async {
    final day = date.text.trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) return;
    unawaited(_loadParty());
    if (original != null || cur == base) return;
    final c = cur;
    final r = await ref.read(servicesProvider).currency.rateOn(c, day);
    // an answer for a date or a currency since changed is dropped
    if (!mounted || c != cur || day != date.text.trim()) return;
    // without a rate for that day, the one of another day is not assumed
    setState(
      () => rate.text = r == null
          ? ''
          : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', ''),
    );
  }

  String docLabel = '';

  /// Moves to the previous/next document of the same type, opening it for
  /// editing (drafts and posted documents) or viewing (cancelled).
  Future<void> _openId(int? n) async {
    if (n == null) {
      toast(context, 'لا يوجد مستند', error: true);
      return;
    }
    if (!await mayLeave() || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    final w = ref;
    final h = await ref.read(servicesProvider).db.q1(
      'SELECT status FROM invoices WHERE id=?',
      [n],
    );
    if (!mounted) return;
    nav.pop(true);
    if (h?['status'] == 'cancelled') {
      await openDocument(ctx, w, 'invoice:$n');
    } else {
      await showInvoiceDialog(
        ctx,
        widget.docType,
        editId: n,
        correct: h?['status'] == 'posted',
      );
    }
  }

  Future<void> _goNeighbor(int dir) async {
    if (widget.editId == null) {
      // a new document: "previous" is the newest saved one, "next" does not exist
      if (dir > 0) {
        toast(context, 'هذا مستند جديد لم يُحفظ بعد', error: true);
        return;
      }
      return _openId(await docLast(ref, 'invoice', docType: widget.docType));
    }
    return _openId(await docNeighbor(ref, 'invoice', widget.editId!, dir));
  }

  Future<void> _goNumber(String t) async {
    final id =
        widget.editId ?? await docLast(ref, 'invoice', docType: widget.docType);
    if (id == null) {
      toast(context, 'لا توجد مستندات', error: true);
      return;
    }
    return _openId(await docByNumber(ref, 'invoice', id, t));
  }

  /// Authorized estimated unit costs (base unit, accounting currency) typed
  /// when selling a product that has no prior cost.
  final Map<int, int> est = {};

  Future<int?> _askEstimate(NeedEstimatedCost e) {
    final c = TextEditingController();
    return showDialog<int>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text('تكلفة تقديرية: ${e.productName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'لا توجد تكلفة سابقة لهذه المادة. أدخل تكلفة الوحدة الأساسية بالعملة المحاسبية؛ تُستخدم مؤقتاً وتُسوّى تلقائياً عند أول شراء.',
            ),
            gap(),
            TF(c, 'التكلفة التقديرية للوحدة', num: true, autofocus: true),
          ],
        ),
        actions: [
          TextButton(
            style: Act.close.quiet,
            onPressed: () => Navigator.pop(dc),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final v = moneyOf(c);
              if (v > 0) Navigator.pop(dc, v);
            },
            child: const Text('اعتماد'),
          ),
        ],
      ),
    );
  }

  /// Loads an existing document into the form (edit a draft, correct a posted
  /// one, or copy as a new document).
  Future<void> _loadForEdit(int id, {required bool copy}) async {
    final db = ref.read(servicesProvider).db;
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) return;
    docLabel = '${h['fiscal_year']}-${h['number']}';
    cur = h['currency_code'] as String;
    contactId = h['contact_id'] as int?;
    rate.text = Fx.fmt(
      h['rate'] as int,
      Fx.rScale,
      trim: true,
    ).replaceAll(',', '');
    String f(int v) => Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');
    if (!copy) date.text = h['date'] as String;
    suppRef.text = (h['supplier_ref'] as String?) ?? '';
    discount.text = (h['discount'] as int) == 0 ? '' : f(h['discount'] as int);
    transportMode = (h['transport_mode'] as String?) ?? 'none';
    freightMode = (h['freight_mode'] as String?) ?? 'none';
    transport.text = widget.docType == 'sale'
        ? ((h['transport_amount'] as int) == 0
              ? ''
              : f(h['transport_amount'] as int))
        : ((h['freight_amount'] as int) == 0
              ? ''
              : f(h['freight_amount'] as int));
    paid.text = (h['paid'] as int) == 0 ? '' : f(h['paid'] as int);
    freightPaid.text = (h['freight_paid'] as int) == 0
        ? ''
        : f(h['freight_paid'] as int);
    boxId = h['cashbox_id'] as int?;
    carrierId = h['freight_carrier_id'] as int?;
    equipId = h['freight_equipment_id'] as int?;
    driverId = h['driver_id'] as int?;
    if (driverId != null) {
      driverTrips.text = '${h['driver_trips']}';
      final r = h['driver_rate'] as int;
      driverRate.text = r == 0 ? '' : f(r);
      driverArea.text = (h['driver_area'] as String?) ?? '';
      await _driverCard(driverId);
      driverCur = (h['driver_currency'] as String?) ?? cardCurrency;
    }
    alloc = (h['alloc_method'] as String?) ?? 'value';
    notes.text = copy ? '' : ((h['notes'] as String?) ?? '');
    if (!copy) {
      tripIds = [...await ref.read(servicesProvider).trading.tripsOf(id)];
      tripQty = {
        for (final t in await db.q(
          'SELECT trip_id,qty FROM trip_allocations WHERE invoice_id=?',
          [id],
        ))
          t['trip_id'] as int: t['qty'] as int,
      };
    }
    final items = await db.q(
      'SELECT * FROM invoice_items WHERE invoice_id=? ORDER BY id',
      [id],
    );
    for (final it in items) {
      final l = _Line(
        productId: it['product_id'] as int,
        unitId: it['unit_id'] as int,
        qty: Fx.fmt(
          it['qty'] as int,
          Fx.qScale,
          trim: true,
        ).replaceAll(',', ''),
        price: f(it['unit_price'] as int),
      );
      final source = it['price_source'] as String?;
      l.kept = true;
      l.manualPrice = source == 'manual';
      l.source = source == 'manual' ? null : source;
      final us = await db.q(
        'SELECT pu.unit_id, u.name FROM product_units pu JOIN units u ON u.id=pu.unit_id WHERE pu.product_id=? AND (pu.unit_id=? OR (pu.active=1 AND pu.factor_confirmed=1)) ORDER BY pu.id',
        [l.productId, l.unitId],
      );
      l.units = us.map((r) => Opt(r['unit_id']!, '${r['name']}')).toList();
      lines.add(l);
    }
    final listed = {
      for (final l in lines)
        if (l.source != null) l.source,
    };
    if (listed.length == 1) wholesale = listed.single == 'wholesale';
  }

  Future<void> _loadOriginal(int id) async {
    final db = ref.read(servicesProvider).db;
    original = await db.q1(
      'SELECT v.*, c.name party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.id=?',
      [id],
    );
    if (original == null) return;
    cur = original!['currency_code'] as String;
    contactId = original!['contact_id'] as int?;
    rate.text = Fx.fmt(
      original!['rate'] as int,
      Fx.rScale,
      trim: true,
    ).replaceAll(',', '');
    final items = await db.q(
      "SELECT i.*, (i.qty_base - COALESCE((SELECT SUM(r.qty_base) FROM invoice_items r JOIN invoices rv ON rv.id=r.invoice_id WHERE r.original_item_id=i.id AND rv.status='posted'),0)) remaining_base, u.name uname FROM invoice_items i JOIN units u ON u.id=i.unit_id WHERE i.invoice_id=? ORDER BY i.id",
      [id],
    );
    for (final it in items) {
      final remBase = it['remaining_base'] as int;
      if (remBase <= 0) continue;
      final maxQty = Fx.mulDiv(remBase, Fx.fScale, it['factor'] as int);
      final l = _Line(
        productId: it['product_id'] as int,
        unitId: it['unit_id'] as int,
        price: Fx.fmt(
          it['unit_price'] as int,
          Fx.mScale,
          trim: true,
        ).replaceAll(',', ''),
        originalItemId: it['id'] as int,
        maxQty: maxQty,
      );
      l.units = [Opt(it['unit_id']!, '${it['uname']}')];
      lines.add(l);
    }
    if (original!['contact_id'] == null) paid.text = '';
  }

  /// Amounts typed by hand in the current currency.
  bool get _hasTypedAmounts =>
      [discount, paid, transport, freightPaid].any((c) => moneyOf(c) != 0) ||
      tripIds.isNotEmpty ||
      lines.any((l) => l.manualPrice && moneyOf(l.price) != 0);

  /// Forces the currency box to show the currency really in use.
  int _curShown = 0;

  Future<void> _onCur(String c, {bool keepRate = false}) async {
    final sv = ref.read(servicesProvider);
    final change = !loading && c != cur;
    if (change && _hasTypedAmounts) {
      // 100 dollars must never silently become 100 pounds
      final ok = await confirm(
        context,
        'تغيير العملة إلى $c سيمسح المبالغ المدخلة بالعملة $cur (الأسعار اليدوية والخصم والنقل والمدفوع والنقلات المختارة) ويعيد تحميل أسعار المواد. هل تريد المتابعة؟',
      );
      if (!mounted) return;
      if (!ok) {
        setState(() => _curShown++);
        return;
      }
    }
    cur = c;
    if (c == base) {
      rate.text = '1';
    } else if (original == null && !keepRate) {
      final d = date.text.trim();
      final r = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(d)
          ? await sv.currency.rateOn(c, d)
          : await sv.currency.latestRate(c);
      if (!mounted || cur != c) return;
      rate.text = r == null
          ? ''
          : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', '');
    }
    if (!keepRate || boxId == null) {
      final bs = boxes.where((b) => b.extra == c).toList();
      boxId = bs.isEmpty ? null : bs.first.id as int;
    }
    if (change) {
      for (final t in [discount, paid, transport, freightPaid]) {
        t.clear();
      }
      tripIds = [];
      tripQty = {};
      for (final l in lines) {
        l.gen++;
        l.newPrice();
        l.price.clear();
      }
      for (final l in [...lines]) {
        await _refreshPrice(l);
        if (!mounted) return;
      }
    }
    if (mounted) setState(() {});
    if (!loading) await _loadParty();
  }

  Future<void> _onProduct(_Line l, Opt? o) async {
    final db = ref.read(servicesProvider).db;
    final gen = ++l.gen;
    bool stale() => !mounted || gen != l.gen || !lines.contains(l);
    l.productId = o?.id as int?;
    // nothing of the previous product may survive the change
    l.units = [];
    l.unitId = null;
    l.factors = {};
    l.stockBase = null;
    l.baseUnit = '';
    l.ret = null;
    l.newPrice();
    l.price.clear();
    setState(() {});
    if (o == null) return;
    final us = await db.q(
      'SELECT pu.unit_id, u.name, pu.can_buy, pu.can_sell, p.base_unit_id FROM product_units pu JOIN units u ON u.id=pu.unit_id JOIN products p ON p.id=pu.product_id WHERE pu.product_id=? AND pu.active=1 AND pu.factor_confirmed=1 AND ${widget.docType == 'sale' ? 'pu.can_sell=1' : 'pu.can_buy=1'} ORDER BY pu.id',
      [l.productId],
    );
    if (stale()) return;
    l.units = us.map((r) => Opt(r['unit_id']!, '${r['name']}')).toList();
    if (us.isNotEmpty) {
      l.unitId =
          (us.where((r) => r['unit_id'] == r['base_unit_id']).firstOrNull ??
                  us.first)['unit_id']
              as int;
    }
    await _refreshPrice(l);
    if (stale()) return;
    await _loadStock(l);
    if (mounted) setState(() {});
  }

  /// Puts the listed price of the line's product, unit and currency; without
  /// one the field is left empty, never holding another choice's price.
  /// [toggle] is the wholesale switch: it moves lines that follow the price
  /// list, never a typed price or one whose origin is unknown.
  Future<void> _refreshPrice(_Line l, {bool toggle = false}) async {
    if (!isSale || isReturn || l.productId == null || l.unitId == null) return;
    if (l.manualPrice || (l.kept && !(toggle && l.source != null))) return;
    final gen = l.gen, pid = l.productId, uid = l.unitId, c = cur;
    final kind = wholesale ? 'wholesale' : 'retail';
    final r = await ref.read(servicesProvider).db.q1(
      'SELECT price FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
      [pid, uid, c, kind],
    );
    if (!mounted ||
        gen != l.gen ||
        !lines.contains(l) ||
        l.manualPrice ||
        uid != l.unitId ||
        c != cur ||
        kind != (wholesale ? 'wholesale' : 'retail')) {
      return;
    }
    l.price.text = r == null
        ? ''
        : Fx.fmt(r['price'] as int, Fx.mScale, trim: true).replaceAll(',', '');
    l.source = r == null ? null : kind;
    l.kept = false;
    setState(() {});
  }

  /// A sale price under what the stock on hand cost; nothing is said when the
  /// cost or the rate is not known.
  bool _belowCost(_Line l) {
    final qty = l.stockBase, value = l.stockValue, f = l.factors[l.unitId];
    if (!isSale || isReturn || f == null || l.price.text.trim().isEmpty) {
      return false;
    }
    if (qty == null || value == null || qty <= 0 || value <= 0) return false;
    final r = cur == base ? Fx.rScale : Fx.tryParse(rate.text, Fx.rScale);
    if (r == null || r <= 0) return false;
    final cost = Fx.mulDiv(value, Fx.toBaseQty(Fx.qScale, f), qty);
    return netPriceBelow(
      moneyOf(l.price),
      subtotal,
      discountV,
      Fx.fromBase(cost, r),
    );
  }

  int _lineTotal(_Line l) =>
      l.ret?.lt ??
      Fx.roundMoney(Fx.lineTotal(qtyOf(l.qty), moneyOf(l.price)), dec);
  int get subtotal => lines.fold(0, (a, l) => a + _lineTotal(l));
  int get discountV {
    if (isReturn) return lines.fold(0, (a, l) => a + (l.ret?.disc ?? 0));
    return moneyOf(discount);
  }

  int get transportV => moneyOf(transport);
  InvoiceTotals get totals => _totals(paidV);
  InvoiceTotals _totals(int paidAmount) => InvoiceTotals.of(
    docType: widget.docType,
    lineTotals: [subtotal],
    discount: discountV,
    transportMode: transportMode,
    transport: transportV,
    paid: paidAmount,
    freightMode: freightMode,
    freight: freightMode == 'none' ? 0 : transportV,
    freightPaid: moneyOf(freightPaid),
  );
  int get total => _totals(0).total; // never depends on what was paid
  int get remaining => totals.remaining;

  /// A sale with no customer can only be cash: nothing typed means all of it.
  /// A purchase is left alone, so a forgotten supplier never empties the box.
  bool get _cashSale => isSale && !isReturn && contactId == null;
  int get paidV => (_cashSale || patternCash) && paid.text.trim().isEmpty
      ? total
      : moneyOf(paid);

  Templates get _tpl =>
      Templates.invoices(ref.read(servicesProvider).accounting);

  Future<void> _useTemplate(Map<String, Object?> t) async {
    bool has(List<Opt> list, Object? id) => list.any((o) => o.id == id);
    final c = t['currency'] as String?;
    if (c != null && c != cur && currencies.any((x) => x['code'] == c)) {
      await _onCur(c);
      // the user kept the old currency and what was typed in it
      if (!mounted || cur != c) return;
    }
    final box = t['box'];
    setState(() {
      if (boxes.any((b) => b.id == box && b.extra == cur)) boxId = box as int;
      if (has(contacts, t['contact'])) contactId = t['contact'] as int;
      patternCash = t['cash'] == true;
      if (widget.docType == 'sale') {
        wholesale = t['wholesale'] == true;
        transportMode = (t['transport'] as String?) ?? 'none';
      } else {
        freightMode = (t['freight'] as String?) ?? 'none';
        if (has(equips, t['equip'])) equipId = t['equip'] as int;
      }
      final note = (t['desc'] as String?) ?? '';
      if (note.isNotEmpty) notes.text = note;
    });
    _loadParty();
    for (final l in lines) {
      await _refreshPrice(l);
    }
    if (!mounted) return;
    if (freightMode == 'own' && has(drivers, t['driver'])) {
      await _onDriver(t['driver'] as int);
    }
    await _loadReceived();
  }

  Future<void> _saveTemplate() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: const Text('نمط جديد'),
        content: TF(name, 'اسم النمط', autofocus: true),
        actions: [
          TextButton(
            style: Act.close.quiet,
            onPressed: () => Navigator.pop(dc, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(style: Act.save.filled, 
            onPressed: () => Navigator.pop(dc, true),
            child: const Text('حفظ النمط'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () async {
      await _tpl.save(name.text, {
        'type': widget.docType,
        'currency': cur,
        'box': boxId,
        'contact': contactId,
        'cash': patternCash || (total > 0 && paidV == total),
        'wholesale': wholesale,
        'transport': transportMode,
        'freight': freightMode,
        'equip': equipId,
        'driver': driverId,
        'desc': notes.text.trim(),
      });
      final all = [
        for (final t in await _tpl.list())
          if (t['type'] == widget.docType) t,
      ];
      if (mounted) setState(() => templates = all);
      // the menu carries a button for each pattern
      ref.read(tickProvider.notifier).bump();
    }, ok: 'تم حفظ النمط');
  }

  InvoiceInput _input({bool post = true}) {
    // a mistyped value stops the save; it never silently drops a line
    for (final (n, l) in lines.indexed) {
      if (isReturn && l.qty.text.trim().isEmpty) continue;
      final started =
          l.productId != null ||
          l.qty.text.trim().isNotEmpty ||
          l.price.text.trim().isNotEmpty;
      if (started && !isReturn && qtyOf(l.qty) <= 0) {
        _bad = l.productId == null ? l.focus : l.qtyFocus;
        throw AppException('أدخل كمية صحيحة في البند ${n + 1} أو احذفه');
      }
    }
    for (final (name, c) in [
      ('الخصم', discount),
      ('المدفوع', paid),
      ('النقل', transport),
      ('المدفوع للناقل', freightPaid),
    ]) {
      if (c.text.trim().isNotEmpty && Fx.tryParse(c.text, Fx.mScale) == null) {
        throw AppException('قيمة «$name» غير صحيحة');
      }
    }
    final ls = lines.where((l) => qtyOf(l.qty) > 0).toList();
    for (final l in ls) {
      final n = lines.indexOf(l) + 1;
      if (l.productId == null || l.unitId == null) {
        _bad = l.focus;
        throw AppException('أكمل بيانات المادة والوحدة في البند $n');
      }
      if (!isReturn && l.price.text.trim().isEmpty) {
        _bad = l.priceFocus;
        throw AppException('السعر غير محدد في البند $n؛ أدخله قبل الحفظ');
      }
      if (l.maxQty != null && qtyOf(l.qty) > l.maxQty!) {
        _bad = l.qtyFocus;
        throw AppException(
          'كمية المرتجع في البند $n تتجاوز المتبقي القابل للإرجاع',
        );
      }
    }
    final r = cur == base ? Fx.rScale : rateOf(rate);
    if (r <= 0) throw AppException('أدخل سعر الصرف');
    return InvoiceInput(
      docType: widget.docType,
      date: date.text.trim(),
      currency: cur,
      rate: r,
      contactId: contactId,
      supplierRef: suppRef.text.trim().isEmpty ? null : suppRef.text.trim(),
      discount: discountV,
      transportMode: widget.docType == 'sale' ? transportMode : 'none',
      transportAmount: widget.docType == 'sale' ? transportV : 0,
      // a draft keeps what was typed: its customer may still be chosen
      paid: post ? paidV : moneyOf(paid),
      cashboxId: boxId,
      notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
      freightMode: widget.docType == 'purchase' ? freightMode : 'none',
      freightAmount: widget.docType == 'purchase' && freightMode != 'none'
          ? transportV
          : 0,
      freightCarrierId: carrierId,
      freightPaid: widget.docType == 'purchase' && freightMode == 'external'
          ? moneyOf(freightPaid)
          : 0,
      freightEquipmentId: equipId,
      driverId: freightMode == 'own' ? driverId : null,
      driverTrips: int.tryParse(driverTrips.text.trim()) ?? 0,
      driverRate: moneyOf(driverRate),
      driverArea: driverArea.text,
      driverCurrency: driverCur,
      trips: freightMode == 'own'
          ? [for (final t in tripIds) TripAllocation(t, tripQty[t])]
          : const [],
      allocMethod: alloc,
      originalInvoiceId: widget.originalInvoiceId,
      requestKey: key,
      items: [
        for (final l in ls)
          ItemInput(
            productId: l.productId!,
            unitId: l.unitId!,
            qty: qtyOf(l.qty),
            unitPrice: moneyOf(l.price),
            originalItemId: l.originalItemId,
            estUnitCost: est[l.productId],
            priceSource: !isSale || isReturn
                ? null
                : l.manualPrice
                ? 'manual'
                : l.source,
          ),
      ],
    );
  }

  /// A negative sale of a product with no cost history needs an authorised
  /// estimate: ask once, remember it for the line and retry (the failed attempt
  /// was rolled back as a whole).
  Future<void> _withEstimate(Future<void> Function() f) async {
    while (true) {
      try {
        await f();
        return;
      } on NeedEstimatedCost catch (e) {
        final v = await _askEstimate(e);
        if (v == null) throw AppException('لم تُحدَّد التكلفة التقديرية');
        est[e.productId] = v;
      }
    }
  }

  /// Which way of saving is running, so its own button shows the wait.
  String _how = '';

  /// The field that stopped the last save: the keyboard goes there.
  FocusNode? _bad;

  Future<void> _new() async {
    if (!await mayLeave() || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    nav.pop(true);
    await showInvoiceDialog(ctx, widget.docType);
  }

  Future<void> _save({
    bool post = true,
    bool print = false,
    bool again = false,
    bool trip = false,
  }) async {
    if (busy) return;
    final sv = ref.read(servicesProvider);
    int? truck;
    if (trip) {
      truck = await _tripTruck();
      if (truck == null || !mounted || busy) return;
    }
    if (post && widget.docType == 'purchase' && widget.editId == null) {
      var waiting = <int>[];
      // what is wrong with the form is said by the save itself
      try {
        waiting = await sv.trading.unselectedTrips(_input(post: post));
      } on AppException catch (_) {}
      if (!mounted) return;
      if (waiting.isNotEmpty &&
          !await confirm(
            context,
            'توجد نقلات مستلمة لهذه المادة لم تخترها (${waiting.map((t) => '#$t').join('، ')}). إن كانت هذه الفاتورة لها فستدخل البضاعة المخزون مرتين. أتحفظ دونها؟',
            yes: 'احفظ دونها',
          )) {
        return;
      }
      if (!mounted || busy) return;
    }
    // the button that logs the load answers "no trip was recorded"
    if (post && widget.docType == 'purchase' && !(trip && tripIds.isEmpty)) {
      var doubts = <String>[];
      try {
        doubts = await sv.trading.tripWarnings(_input(post: post));
      } on AppException catch (_) {}
      if (!mounted) return;
      if (doubts.isNotEmpty &&
          !await confirm(
            context,
            '${doubts.join('\n')}\nأتحفظ على هذا الحال؟',
            yes: 'احفظ',
          )) {
        return;
      }
      if (!mounted || busy) return;
    }
    var reason = '';
    if (widget.editId != null && widget.correct) {
      final r = await askReason(context);
      if (r == null || !mounted || busy) return;
      reason = r;
    }
    setState(() {
      busy = true;
      _how = trip
          ? 'trip'
          : (again ? 'again' : (print ? 'print' : (post ? 'post' : 'draft')));
    });
    int? id;
    final ok = await guard(
      context,
      // the invoice and its load are saved together or not at all
      () => _withEstimate(
        () => sv.db.transaction(() async {
          final inp = _input(post: post);
          if (widget.editId != null && widget.correct) {
            id = await sv.trading.correctPosted(widget.editId!, inp, reason);
          } else if (widget.editId != null) {
            id = await sv.trading.updateDraft(widget.editId!, inp, post: post);
          } else {
            id = post
                ? await sv.trading.saveAndPost(inp)
                : await sv.trading.saveDraft(inp);
          }
          if (truck != null) await sv.trading.recordTrip(id!, truck);
        }),
      ),
      ok: trip
          ? 'تم ترحيل المستند وتسجيل النقلة'
          : widget.correct
          ? 'تم تعديل المستند'
          : (post ? 'تم ترحيل المستند' : 'تم حفظ المسودة'),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (!ok) {
      final bad = _bad;
      _bad = null;
      // after the button that was pressed has settled
      if (bad != null) {
        final i = lines.indexWhere(
          (l) => [l.focus, l.qtyFocus, l.priceFocus].contains(bad),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) => _focusLine(i, bad));
      }
      return;
    }
    ref.read(tickProvider.notifier).bump();
    markClean();
    if (post && id != null && !await sv.issues.sealPosted(id!) && mounted) {
      toast(context, pendingSeal, error: true);
    }
    if (!mounted) return;
    if (again) {
      final nav = Navigator.of(context, rootNavigator: true);
      final ctx = Windows.i.stable(nav.context);
      final day = date.text.trim();
      final InvoiceKeep next = (currency: cur, rate: rate.text, box: boxId);
      nav.pop(true);
      if (ctx.mounted) {
        await showInvoiceDialog(ctx, widget.docType, date: day, keep: next);
      }
      return;
    }
    if (!print || id == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() => busy = true);
    var printed = false;
    var label = '', why = '';
    try {
      final doc = await invoiceDoc(sv, id!);
      label = doc.title;
      final r = await ExportService.print(doc);
      printed = r.ok;
      why = r.message;
    } catch (e) {
      why = '$e';
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (printed) {
      Navigator.pop(context, true);
      return;
    }
    // show the saved document, where it can only be printed again
    final nav = Navigator.of(context, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    final w = ref;
    toast(
      context,
      'تم حفظ $label. $why. يمكنك إعادة الطباعة دون إعادة الحفظ.',
      error: true,
    );
    nav.pop(true);
    await openDocument(ctx, w, 'invoice:$id');
  }

  /// The truck the load goes to: the one that brought it, else the trailer,
  /// else the one chosen from a list.
  Future<int?> _tripTruck() async {
    if (freightMode == 'own' && equipId != null) return equipId;
    final trailers = [
      for (final e in equips)
        if (e.label.contains('تريلا')) e,
    ];
    if (trailers.length == 1) return trailers.single.id as int;
    if (equips.isEmpty) {
      toast(context, 'لا توجد آليات مسجَّلة', error: true);
      return null;
    }
    return showDialog<int>(
      context: context,
      builder: (dc) => SimpleDialog(
        title: const Text('النقلة على أي آلية؟'),
        children: [
          for (final e in equips)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dc, e.id as int),
              child: Text(e.label),
            ),
        ],
      ),
    );
  }

  Future<void> _fillFromTrips() async {
    if (equipId == null) {
      toast(context, 'اختر الآلية أولاً', error: true);
      return;
    }
    final trips = await ref
        .read(servicesProvider)
        .equipment
        .selectableTrips(equipId!, cur, date.text, forInvoiceId: widget.editId);
    if (!mounted) return;
    if (trips.isEmpty) {
      toast(context, 'لا توجد نقلات واردة غير مرتبطة بهذه الآلية', error: true);
      return;
    }
    final seeCost = ref.read(sessionProvider).allows('cost.view');
    final sel = {...tripIds};
    // billing quantity per trip (defaults to what is still unbilled)
    final qtyCtl = {
      for (final t in trips)
        t['id'] as int: TextEditingController(
          text: Fx.fmt(
            tripQty[t['id']] ?? t['qty_remaining'] as int,
            Fx.qScale,
            trim: true,
          ).replaceAll(',', ''),
        ),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, setD) => AlertDialog(
          title: const Text('اختر النقلات وكميات الفوترة'),
          content: SizedBox(
            width: 640,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final t in trips)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Checkbox(
                          value: sel.contains(t['id'] as int),
                          onChanged: (v) => setD(
                            () => v == true
                                ? sel.add(t['id'] as int)
                                : sel.remove(t['id'] as int),
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'نقلة #${t['id']}  •  ${t['date']}  •  ${(t['pname'] as String?) ?? 'بدون مادة'}  •  ${t['gstatus'] == 'partial' ? 'مفوترة جزئياً' : 'غير مفوترة'}',
                              ),
                              Text(
                                'مستلم ${Fx.fmt(t['qty_received'] as int, Fx.qScale, trim: true)} • مفوتر ${Fx.fmt(t['qty_invoiced'] as int, Fx.qScale, trim: true)} • متبقٍ ${Fx.fmt(t['qty_remaining'] as int, Fx.qScale, trim: true)} ${seeCost ? ' • تكلفة مؤقتة متبقية ${Fx.fmt((t['remaining_unbilled_cost'] as int?) ?? 0, Fx.mScale, trim: true)}' : ''} • أجرة غير محمّلة ${Fx.fmt(t['freight_rem'] as int, Fx.mScale, trim: true)}',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 90,
                          child: TextField(
                            controller: qtyCtl[t['id'] as int],
                            decoration: const InputDecoration(
                              labelText: 'كمية الفوترة',
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              style: Act.close.quiet,
              onPressed: () => Navigator.pop(dc, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dc, true),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    var total = 0;
    final qtys = <int, int>{};
    for (final t in trips.where((t) => sel.contains(t['id'] as int))) {
      final rem = t['qty_remaining'] as int;
      final q = Fx.tryParse(qtyCtl[t['id'] as int]!.text, Fx.qScale) ?? 0;
      if (q <= 0 || q > rem) {
        if (mounted) {
          toast(
            context,
            'كمية الفوترة للنقلة #${t['id']} يجب ألا تتجاوز المتبقي ${Fx.qty(rem)}',
            error: true,
          );
        }
        return;
      }
      qtys[t['id'] as int] = q;
      total += EquipmentService.freightFor(
        t['trip_total'] as int,
        t['qty_received'] as int,
        t['qty_invoiced'] as int,
        q,
      );
    }
    tripIds = qtys.keys.toList();
    tripQty = qtys;
    if (tripIds.isNotEmpty) {
      driverTrips.text =
          '${trips.where((t) => qtys.containsKey(t['id'])).fold<int>(0, (a, t) => a + (t['trips_count'] as int))}';
    }
    transport.text = Fx.fmt(total, Fx.mScale, trim: true).replaceAll(',', '');
    setState(() {});
    await _loadReceived();
  }

  /// Always visible under the lines: what will be posted and where the party
  /// stands before and after it.
  /// The buttons a normal sale does not need.
  List<({String how, String label, IconData icon, VoidCallback run})>
  _lessUsed() => [
    if (!isReturn && ref.watch(sessionProvider).allows('equipment.trips'))
      (
        how: 'trip',
        label: 'حفظ ورحّل للنقلات',
        icon: Icons.local_shipping_outlined,
        run: () => _save(trip: true),
      ),
    if (widget.editId == null && !isReturn)
      (
        how: 'template',
        label: 'حفظ كنمط',
        icon: Icons.bookmark_add_outlined,
        run: _saveTemplate,
      ),
    // a posted document cannot go back to a draft
    if (!widget.correct)
      (
        how: 'draft',
        label: 'حفظ كمسودة',
        icon: Icons.drafts_outlined,
        run: () => _save(post: false),
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final titleType = typeLabel(widget.docType);
    final isPurchase = widget.docType == 'purchase';
    final cashBoxes = boxes.where((b) => b.extra == cur).toList();
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): () => _save(),
          once(LogicalKeyboardKey.keyP, control: true): () =>
              _save(print: true),
          if (widget.editId == null && !isReturn)
            once(LogicalKeyboardKey.keyS, control: true, shift: true): () =>
                _save(again: true),
          once(LogicalKeyboardKey.escape): closeWindow,
          if (!isReturn) ...{
            once(LogicalKeyboardKey.keyN, control: true): _new,
            once(LogicalKeyboardKey.insert): _addLine,
            once(LogicalKeyboardKey.home, control: true): () async {
              if (!typingNow()) {
                _openId(
                  await docFirst(ref, 'invoice', docType: widget.docType),
                );
              }
            },
            once(LogicalKeyboardKey.end, control: true): () async {
              if (!typingNow()) {
                _openId(await docLast(ref, 'invoice', docType: widget.docType));
              }
            },
          },
          once(LogicalKeyboardKey.delete, control: true): _removeFocusedLine,
          // find a material: the next free line, or a new one
          once(LogicalKeyboardKey.keyF, control: true): () {
            final free = lines.where((l) => l.productId == null).firstOrNull;
            free == null ? _addLine() : free.focus.requestFocus();
          },
          if (!isReturn)
            once(LogicalKeyboardKey.keyV, control: true, shift: true):
                _pasteLines,
        },
        child: Dialog(
          insetPadding: const EdgeInsets.all(16),
          shape: widget.editId != null ? editShape : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280, maxHeight: 900),
            child: loading
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : _Fit(
                    // saving is always on screen, however short the window
                    footer: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        BusyButton(
                          busy: busy && _how == 'post',
                          onPressed: busy ? null : () => _save(),
                          icon: Icons.check,
                          label: 'حفظ وترحيل (Ctrl+S)',
                        ),
                        BusyButton(
                          act: Act.print,
                          kind: BusyKind.outlined,
                          busy: busy && _how == 'print',
                          onPressed: busy ? null : () => _save(print: true),
                          icon: Icons.print,
                          label: 'حفظ وطباعة (Ctrl+P)',
                        ),
                        // a narrow window keeps the main buttons on one
                        // row and the rest one click away
                        if (MediaQuery.sizeOf(context).width < 1100)
                          MenuAnchor(
                            menuChildren: [
                              for (final x in _lessUsed())
                                MenuItemButton(
                                  leadingIcon: Icon(x.icon),
                                  onPressed: busy ? null : x.run,
                                  child: Text(x.label),
                                ),
                            ],
                            builder: (_, menu, _) => OutlinedButton.icon(
                              onPressed: () =>
                                  menu.isOpen ? menu.close() : menu.open(),
                              icon: const Icon(Icons.more_horiz),
                              label: const Text('المزيد'),
                            ),
                          )
                        else
                          for (final x in _lessUsed())
                            BusyButton(
                              kind: BusyKind.outlined,
                              busy: busy && _how == x.how,
                              onPressed: busy ? null : x.run,
                              icon: x.icon,
                              label: x.label,
                            ),
                        OutlinedButton(
                          style: Act.close.quiet,
                          onPressed: closeWindow,
                          child: const Text('إغلاق (Esc)'),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.editId != null) ...[
                          const EditBanner(),
                          gap(8),
                        ],
                        Row(
                          children: [
                            Flexible(
                              // the title gets room before the spacers do
                              flex: 4,
                              child: Text(
                                bidi(
                                  widget.editId != null
                                      ? 'تعديل $titleType'
                                      : '$titleType ${titleType.startsWith('فاتورة') ? 'جديدة' : 'جديد'}${original != null ? ' - على الفاتورة ${docNo(original!)}' : ''}',
                                ),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: widget.editId != null
                                      ? C.danger
                                      : C.primary,
                                ),
                              ),
                            ),
                            if (widget.editId != null) ...[gap(), _status()],
                            const Spacer(),
                            // number and previous/next share the title row, so
                            // the lines keep the height on small screens
                            if (!isReturn) ...[
                              DocNavBar(
                                label: widget.editId == null
                                    ? 'جديد'
                                    : docLabel,
                                onPrev: () => _goNeighbor(-1),
                                onNext: () => _goNeighbor(1),
                                onJump: _goNumber,
                              ),
                              const Spacer(),
                              _barButton(
                                'جديد (Ctrl+N)',
                                Icons.add,
                                busy ? null : _new,
                              ),
                              if (widget.editId != null)
                                _barButton(
                                  'طباعة المحفوظ',
                                  Icons.print,
                                  () => openDocument(
                                    context,
                                    ref,
                                    'invoice:${widget.editId}',
                                  ),
                                ),
                            ],
                            if (isSale && !isReturn)
                              FilterChip(
                                label: Text(
                                  lines.map((l) => l.source).nonNulls.toSet().length > 1
                                      ? 'سعر الجملة (أسعار مختلطة)'
                                      : 'سعر الجملة',
                                ),
                                selected: wholesale,
                                onSelected: (v) async {
                                  wholesale = v;
                                  for (final l in lines) {
                                    await _refreshPrice(l, toggle: true);
                                  }
                                  setState(() {});
                                },
                              ),
                          ],
                        ),
                        if (widget.editId == null && templates.isNotEmpty) ...[
                          gap(6),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final t in templates)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: 6,
                                    ),
                                    child: ActionChip(
                                      label: Text('${t['name']}'),
                                      onPressed: () => _useTemplate(t),
                                    ),
                                  ),
                                if (patternCash)
                                  const Text(
                                    'نقدي: يُدفع كامل المبلغ',
                                    style: TextStyle(color: C.accent),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        gap(10),
                        Row(
                          children: [
                            Expanded(
                              child: DateF(date, 'التاريخ', onChanged: _onDate),
                            ),
                            gap(),
                            Expanded(
                              flex: 2,
                              child: isReturn
                                  ? InputDecorator(
                                      decoration: InputDecoration(
                                        labelText: isSale ? 'الزبون' : 'المورد',
                                      ),
                                      child: Text(
                                        original?['party']?.toString() ??
                                            'نقدي',
                                      ),
                                    )
                                  : Picker(
                                      label: isSale
                                          ? 'الزبون (اتركه فارغاً: نقدي)'
                                          : 'المورد',
                                      noResults: isSale
                                          ? 'لا يوجد زبون بهذا الاسم: امسحه للبيع النقدي، أو أضفه من «الزبائن والموردون»'
                                          : 'لا يوجد مورد بهذا الاسم: أضفه من «الزبائن والموردون»',
                                      options: contacts,
                                      value: contactId,
                                      onChanged: (o) {
                                        setState(
                                          () => contactId = o?.id as int?,
                                        );
                                        _loadParty();
                                        // The invoice follows the account's currency.
                                        final c = o?.extra as String?;
                                        if (c != null &&
                                            c != cur &&
                                            currencies.any(
                                              (x) => x['code'] == c,
                                            )) {
                                          _onCur(c);
                                        }
                                      },
                                    ),
                            ),
                            gap(),
                            SizedBox(
                              width: 110,
                              child: IgnorePointer(
                                ignoring: isReturn,
                                child: DD(
                                  key: ValueKey('cur-$cur-$_curShown'),
                                  label: 'العملة',
                                  options: [
                                    for (final c in currencies)
                                      Opt(c['code']!, '${c['code']}'),
                                  ],
                                  value: cur,
                                  onChanged: (v) => _onCur(v as String),
                                ),
                              ),
                            ),
                            if (cur != base) ...[
                              gap(),
                              SizedBox(
                                width: 130,
                                child: _figured(
                                  () => TF(
                                    rate,
                                    'سعر الصرف (${base}/$cur)',
                                    num: true,
                                    readOnly: isReturn,
                                    error:
                                        isReturn ||
                                            (Fx.tryParse(
                                                      rate.text,
                                                      Fx.rScale,
                                                    ) ??
                                                    0) >
                                                0
                                        ? null
                                        : 'أدخل سعر هذا التاريخ',
                                    onChanged: (_) => _refigure(),
                                  ),
                                ),
                              ),
                            ],
                            if (isPurchase) ...[
                              gap(),
                              SizedBox(
                                width: 130,
                                child: TF(suppRef, 'رقم الوصل'),
                              ),
                            ],
                          ],
                        ),
                        gap(10),
                        Expanded(child: _linesTable()),
                        gap(8),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (!isReturn)
                              SizedBox(
                                width: 120,
                                child: TF(
                                  discount,
                                  'الخصم',
                                  num: true,
                                  onChanged: (_) => _refigure(),
                                ),
                              ),
                            if (widget.docType == 'sale' ||
                                isPurchase && !isReturn) ...[
                              TextButton.icon(
                                onPressed: () => setState(
                                  () => _S.transportOpen = !_S.transportOpen,
                                ),
                                icon: Icon(
                                  _S.transportOpen
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                ),
                                label: Text(_transportSummary),
                              ),
                              if (_S.transportOpen) ..._transportFields(),
                            ],
                          ],
                        ),
                        gap(8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 130,
                              child: TF(
                                paid,
                                isReturn
                                    ? (isSale
                                          ? 'المسترد نقداً'
                                          : 'المقبوض نقداً')
                                    : (isSale ? 'المقبوض' : 'المدفوع'),
                                num: true,
                                onChanged: (_) => _refigure(),
                              ),
                            ),
                            // a cash sale is the usual case: one press
                            if (!isReturn)
                              _figured(
                                () => total <= 0
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding:
                                            const EdgeInsetsDirectional.only(
                                              start: 6,
                                            ),
                                        child: OutlinedButton(
                                          onPressed: () {
                                            paid.text = Fx.fmt(
                                              total,
                                              Fx.mScale,
                                              trim: true,
                                            );
                                            _refigure();
                                          },
                                          child: const Text('كامل المبلغ'),
                                        ),
                                      ),
                              ),
                            gap(),
                            SizedBox(
                              width: 180,
                              child: DD(
                                label: 'الصندوق',
                                options: cashBoxes,
                                value: boxId,
                                onChanged: (v) =>
                                    setState(() => boxId = v as int?),
                              ),
                            ),
                            gap(),
                            Expanded(child: TF(notes, 'ملاحظات')),
                          ],
                        ),
                        gap(8),
                        _figured(_totalsBar),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
