import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/templates.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../treasury/voucher_dialog.dart' show voucherTypes;

const _invoiceTypes = {'sale': 'فاتورة مبيعات', 'purchase': 'فاتورة مشتريات'};

/// Adding, editing and deleting the ready-made invoices and vouchers.
class TemplatesTab extends ConsumerStatefulWidget {
  const TemplatesTab({super.key});
  @override
  ConsumerState<TemplatesTab> createState() => _TemplatesTabState();
}

class _TemplatesTabState extends ConsumerState<TemplatesTab> {
  List<Map<String, Object?>> invoices = [], vouchers = [];
  final _lists = <String, List<Opt>>{};
  bool loading = true;

  Templates get _inv =>
      Templates.invoices(ref.read(servicesProvider).accounting);
  Templates get _vch =>
      Templates.vouchers(ref.read(servicesProvider).accounting);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    Future<List<Opt>> opts(String sql) async => [
      for (final DRow r in await db.q(sql)) Opt(r['id']!, '${r['name']}'),
    ];
    _lists['box'] = await opts(
      "SELECT id,name||' ('||currency_code||')' name FROM cashboxes WHERE active=1 ORDER BY id",
    );
    _lists['currency'] = await opts(
      'SELECT code id,code name FROM currencies WHERE active=1 ORDER BY is_base DESC',
    );
    _lists['contact'] = await opts(
      'SELECT id,name FROM contacts WHERE active=1 ORDER BY name',
    );
    _lists['employee'] = await opts(
      'SELECT id,name FROM employees WHERE active=1 ORDER BY name',
    );
    _lists['expType'] = await opts(
      'SELECT id,name FROM expense_types WHERE active=1 ORDER BY id',
    );
    _lists['equip'] = await opts(
      'SELECT id,name FROM equipment WHERE active=1 ORDER BY id',
    );
    _lists['partner'] = [
      for (final p in await sv.partners.list())
        if (p.active) Opt(p.code, p.name),
    ];
    final i = await _inv.list(), v = await _vch.list();
    if (!mounted) return;
    setState(() {
      invoices = i;
      vouchers = v;
      loading = false;
    });
  }

  String _name(String list, Object? id) =>
      _lists[list]?.where((o) => o.id == id).firstOrNull?.label ?? '';

  String _summary(Map<String, Object?> t, bool invoice) => [
    (invoice ? _invoiceTypes : voucherTypes)[t['type']] ?? '',
    if (invoice) '${t['currency'] ?? ''}',
    if (invoice) t['cash'] == true ? 'نقدي' : 'آجل',
    if (t['wholesale'] == true) 'سعر الجملة',
    _name('box', t['box']),
    _name('contact', t['contact']),
    _name('employee', t['employee']),
    _name('expType', t['expType']),
    _name('equip', t['equip']),
    _name('partner', t['partner']),
  ].where((x) => x.isNotEmpty).join(' • ');

  Future<void> _edit(Map<String, Object?>? old, bool invoice) async {
    final t = <String, Object?>{
      if (old == null) 'type': invoice ? 'sale' : 'expense',
      ...?old,
    };
    final name = TextEditingController(text: '${t['name'] ?? ''}'),
        desc = TextEditingController(text: '${t['desc'] ?? ''}'),
        amount = TextEditingController(text: '${t['amount'] ?? ''}');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, setD) {
          final type = t['type'] as String;
          Widget pick(String label, String key, [String? list]) => Padding(
            padding: const EdgeInsets.only(top: 10),
            child: DD(
              key: ValueKey('$type-$key'),
              label: label,
              options: _lists[list ?? key]!,
              value: t[key],
              allowNone: true,
              onChanged: (v) => setD(() => t[key] = v),
            ),
          );
          Widget flag(String label, String key) => SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(label),
            value: t[key] == true,
            onChanged: (v) => setD(() => t[key] = v),
          );
          Widget choice(String label, String key, List<Opt> options) => Padding(
            padding: const EdgeInsets.only(top: 10),
            child: DD(
              key: ValueKey('$type-$key'),
              label: label,
              options: options,
              value: t[key] ?? 'none',
              onChanged: (v) => setD(() => t[key] = v),
            ),
          );
          return AlertDialog(
            title: Text(old == null ? 'نمط جديد' : 'تعديل النمط'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TF(name, 'اسم النمط', autofocus: true),
                    gap(),
                    DD(
                      label: 'نوع المستند',
                      options: [
                        for (final e
                            in (invoice ? _invoiceTypes : voucherTypes).entries)
                          Opt(e.key, e.value),
                      ],
                      value: type,
                      onChanged: (v) => setD(() => t['type'] = v),
                    ),
                    if (invoice) ...[
                      pick('العملة', 'currency'),
                      pick('الصندوق', 'box'),
                      pick(type == 'sale' ? 'الزبون' : 'المورد', 'contact'),
                      flag('نقدي (يُدفع كامل المبلغ)', 'cash'),
                      if (type == 'sale') ...[
                        flag('سعر الجملة', 'wholesale'),
                        choice('النقل للزبون', 'transport', const [
                          Opt('none', 'بدون نقل'),
                          Opt('included', 'النقل ضمن السعر'),
                          Opt('separate', 'أجرة نقل منفصلة'),
                        ]),
                      ] else ...[
                        choice('نقل المشتريات', 'freight', const [
                          Opt('none', 'بدون'),
                          Opt('own', 'تريلا المركز'),
                          Opt('external', 'متعهد خارجي'),
                        ]),
                        if (t['freight'] == 'own') ...[
                          pick('الآلية', 'equip'),
                          pick('السائق', 'driver', 'employee'),
                        ],
                      ],
                    ] else ...[
                      pick('الصندوق', 'box'),
                      if (type == 'transfer' || type == 'exchange')
                        pick('إلى صندوق', 'toBox', 'box'),
                      if (type == 'expense') ...[
                        pick('حساب المصروف', 'expType'),
                        pick('الآلية', 'equip'),
                      ],
                      if (type == 'receipt' || type == 'payment')
                        pick(
                          type == 'receipt' ? 'الزبون' : 'المورد',
                          'contact',
                        ),
                      if (type == 'advance' || type == 'wage')
                        pick('العامل', 'employee'),
                      if (type == 'capital' || type == 'drawing')
                        pick('الشريك', 'partner'),
                      gap(),
                      TF(amount, 'المبلغ (اختياري)', num: true),
                    ],
                    gap(),
                    TF(desc, invoice ? 'ملاحظات' : 'البيان'),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(style: Act.close.quiet, 
                onPressed: () => Navigator.pop(dc, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(style: Act.save.filled, 
                onPressed: () => Navigator.pop(dc, true),
                child: const Text('حفظ النمط'),
              ),
            ],
          );
        },
      ),
    );
    if (saved != true || !mounted) return;
    await guard(context, () async {
      final typed = amount.text.trim();
      if (typed.isNotEmpty && Fx.tryParse(typed, Fx.mScale) == null) {
        throw AppException('المبلغ غير صحيح');
      }
      t['desc'] = desc.text.trim();
      t['amount'] = typed;
      await (invoice ? _inv : _vch).save(
        name.text,
        t,
        replacing: old?['name'] as String?,
      );
    }, ok: 'تم حفظ النمط');
    ref.read(tickProvider.notifier).bump();
    await _load();
  }

  Future<void> _delete(String name, bool invoice) async {
    if (!await confirm(context, 'حذف النمط «$name»؟', yes: 'حذف')) return;
    await (invoice ? _inv : _vch).remove(name);
    ref.read(tickProvider.notifier).bump();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    final canEdit = ref.watch(sessionProvider)!.can('settings:edit');
    List<Widget> section(
      String title,
      List<Map<String, Object?>> all,
      bool invoice,
    ) => [
      Row(
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          gap(),
          if (canEdit)
            OutlinedButton.icon(style: Act.add.quiet, 
              onPressed: () => _edit(null, invoice),
              icon: const Icon(Icons.add),
              label: Text(invoice ? 'نمط فاتورة' : 'نمط سند'),
            ),
        ],
      ),
      if (all.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('لا أنماط بعد', style: TextStyle(color: C.muted)),
        ),
      for (final t in all)
        Card(
          child: ListTile(
            title: Text('${t['name']}'),
            subtitle: Text(_summary(t, invoice)),
            trailing: canEdit
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(color: Act.edit.ink, 
                        tooltip: 'تعديل',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () => _edit(t, invoice),
                      ),
                      IconButton(color: Act.delete.ink, 
                        tooltip: 'حذف',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete('${t['name']}', invoice),
                      ),
                    ],
                  )
                : null,
          ),
        ),
      gap(),
    ];
    return ListView(
      children: [
        const Text(
          'النمط يملأ حقول الفاتورة أو السند بقيمك المعتادة. لا يغيّر طريقة تسجيله في الحسابات.',
          style: TextStyle(color: C.muted),
        ),
        gap(),
        ...section('أنماط الفواتير', invoices, true),
        ...section('أنماط السندات', vouchers, false),
      ],
    );
  }
}
