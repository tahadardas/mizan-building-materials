import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../sales/invoice_dialog.dart';
import '../sales/invoice_doc.dart';

/// Invoice list for one type (sale or purchase) incl. its returns.
class InvoicesScreen extends ConsumerStatefulWidget {
  const InvoicesScreen({super.key, required this.docType});
  final String docType;
  @override
  ConsumerState<InvoicesScreen> createState() => _S();
}

class _S extends ConsumerState<InvoicesScreen> {
  final q = TextEditingController();
  final from = TextEditingController(text: monthStart()),
      to = TextEditingController(text: today());
  final deb = Debouncer();
  late Future<List<DRow>> f;
  String kind = 'main'; // main | returns

  String get type =>
      kind == 'main' ? widget.docType : '${widget.docType}_return';
  String get module => widget.docType == 'sale' ? 'sales' : 'purchases';

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<List<DRow>> _load() => ref.read(servicesProvider).db.q(
    "SELECT v.id,v.fiscal_year,v.number,v.date,v.status,v.currency_code cur,v.total,v.paid,v.remaining,v.doc_type,c.name party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.doc_type=? AND v.date BETWEEN ? AND ? AND (COALESCE(c.name,'نقدي') LIKE ? OR CAST(v.number AS TEXT) LIKE ?) ORDER BY v.date DESC, v.id DESC LIMIT 500",
    [type, from.text, to.text, '%${q.text.trim()}%', '%${q.text.trim()}%'],
  );

  void reload() => setState(() => f = _load());

  @override
  void dispose() {
    deb.dispose();
    super.dispose();
  }

  Future<void> _view(DRow r) async {
    final sv = ref.read(servicesProvider);
    final s = ref.read(sessionProvider)!;
    final doc = await invoiceDoc(sv, r['id'] as int);
    if (!mounted) return;
    final posted = r['status'] == 'posted';
    await showDocPreview(
      context,
      doc,
      actions: [
        if (r['status'] == 'draft' && s.can('$module:add'))
          FilledButton(
            onPressed: () async {
              if (await guard(
                context,
                () => sv.trading.postDraft(r['id'] as int),
                ok: 'تم الترحيل',
              )) {
                ref.read(tickProvider.notifier).bump();
                if (mounted) Navigator.pop(context);
                reload();
              }
            },
            child: const Text('ترحيل المسودة'),
          ),
        if (kind == 'main' && r['status'] == 'draft' && s.can('$module:edit'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(context);
              await showInvoiceDialog(
                this.context,
                r['doc_type'] as String,
                editId: r['id'] as int,
              );
              reload();
            },
            child: const Text('تعديل المسودة'),
          ),
        if (posted && kind == 'main' && s.can('$module:edit'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(context);
              await showInvoiceDialog(
                this.context,
                r['doc_type'] as String,
                editId: r['id'] as int,
                correct: true,
              );
              reload();
            },
            child: const Text('تصحيح'),
          ),
        if (kind == 'main' &&
            !(r['doc_type'] as String).endsWith('_return') &&
            s.can('$module:add'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(context);
              await showInvoiceDialog(
                this.context,
                r['doc_type'] as String,
                copyId: r['id'] as int,
              );
              reload();
            },
            child: const Text('نسخ'),
          ),
        if (posted && kind == 'main' && s.can('$module:add'))
          OutlinedButton(
            onPressed: () async {
              Navigator.pop(context);
              await showInvoiceDialog(
                this.context,
                '${widget.docType}_return',
                originalInvoiceId: r['id'] as int,
              );
              reload();
            },
            child: const Text('إنشاء مرتجع'),
          ),
        if (r['status'] != 'cancelled' && s.can('$module:cancel'))
          OutlinedButton(
            onPressed: () => _cancel(r),
            child: const Text('إلغاء المستند'),
          ),
      ],
    );
  }

  Future<void> _cancel(DRow r) async {
    final sv = ref.read(servicesProvider);
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إلغاء المستند'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'سيتم عكس الأثر المحاسبي والمخزني بقيود موثقة ولا يُحذف المستند.',
            ),
            gap(),
            TF(reason, 'سبب الإلغاء'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('تأكيد الإلغاء'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (await guard(
      context,
      () => sv.trading.cancel(
        r['id'] as int,
        reason.text.trim().isEmpty ? 'بدون سبب' : reason.text.trim(),
      ),
      ok: 'تم الإلغاء',
    )) {
      ref.read(tickProvider.notifier).bump();
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    final isSale = widget.docType == 'sale';
    return Column(
      children: [
        pageTitle(
          isSale ? 'المبيعات' : 'المشتريات',
          actions: [
            if (s.can('$module:add'))
              FilledButton.icon(
                onPressed: () async {
                  await showInvoiceDialog(context, widget.docType);
                  reload();
                },
                icon: const Icon(Icons.add),
                label: Text(isSale ? 'فاتورة بيع جديدة' : 'فاتورة شراء جديدة'),
              ),
          ],
        ),
        Row(
          children: [
            SizedBox(
              width: 240,
              child: TextField(
                controller: q,
                onChanged: (_) => deb(reload),
                decoration: InputDecoration(
                  hintText: isSale
                      ? 'بحث بالزبون أو الرقم'
                      : 'بحث بالمورد أو الرقم',
                  prefixIcon: const Icon(Icons.search, size: 20),
                ),
              ),
            ),
            gap(),
            SizedBox(width: 180, child: DateF(from, 'من', onChanged: reload)),
            gap(),
            SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: reload)),
            gap(),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'main', label: Text('الفواتير')),
                ButtonSegment(value: 'returns', label: Text('المرتجعات')),
              ],
              selected: {kind},
              onSelectionChanged: (v) {
                kind = v.first;
                reload();
              },
            ),
          ],
        ),
        gap(),
        Expanded(
          child: AsyncBox<List<DRow>>(
            future: f,
            builder: (_, rows) => DataGrid(
              cols: [
                Col('الرقم', 'number', fmt: docNo),
                const Col('التاريخ', 'date'),
                Col(
                  isSale ? 'الزبون' : 'المورد',
                  'party',
                  flex: 2,
                  fmt: (r) => (r['party'] ?? 'نقدي').toString(),
                ),
                const Col('الإجمالي', 'total', type: CT.money, curKey: 'cur'),
                const Col('المدفوع', 'paid', type: CT.money, curKey: 'cur'),
                const Col(
                  'المتبقي',
                  'remaining',
                  type: CT.money,
                  curKey: 'cur',
                ),
                const Col('العملة', 'cur'),
                const Col('الحالة', 'status', type: CT.status),
              ],
              rows: rows,
              onOpen: _view,
              menu: [
                MenuAct('عرض / طباعة', _view, icon: Icons.visibility),
                if (s.can('$module:cancel'))
                  MenuAct(
                    'إلغاء',
                    _cancel,
                    icon: Icons.block,
                    when: (r) => r['status'] != 'cancelled',
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
