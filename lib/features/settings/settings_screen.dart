import '../../app/actions.dart';
import '../../app/version.dart';
import '../../core/database/app_database.dart';
import '../designer/templates_page.dart';
import 'recycle_bin.dart';
import '../reports/year_close.dart';
import '../../core/widgets/paged.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/permissions/permissions.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/currency/currency_service.dart';
import '../../core/fixed.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import 'audit_view.dart';
import 'maintenance_card.dart';
import 'templates_tab.dart';
import 'policies_tab.dart';
import 'users_backup.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider)!;
    return TabsPage(
      section: Sec.settings,
      tabs: [
        ('بيانات المركز', const _Center()),
        ('السياسات', const PoliciesTab()),
        ('العملات وأسعار الصرف', const _Currencies()),
        ('الخدمات', MasterScreen(_svc)),
        ('إدارة الأنماط', const TemplatesTab()),
        ('مصمم الفواتير والتقارير', const PrintTemplatesPage()),
        if (s.can('users:view')) ('المستخدمون والصلاحيات', const UsersTab()),
        if (s.can('backup:view')) ('النسخ الاحتياطي', const BackupTab()),
        ('الصيانة والفترات', const _System()),
        if (s.can('settings:view')) ('سجل التدقيق', const _Audit()),
        if (s.can('settings:view')) ('سلة المحذوفات', const RecycleBin()),
      ],
    );
  }
}

const _svc = MasterConfig(
  title: 'خدمة',
  table: 'service_items',
  module: 'settings',
  cols: [
    Col('الخدمة', 'name', flex: 3),
    Col(
      'السعر الافتراضي',
      'default_price',
      type: CT.money,
      curKey: 'currency_code',
    ),
    Col('العملة', 'currency_code'),
    Col('فعالة', 'active', type: CT.bool_),
  ],
  fields: [
    FieldSpec('name', 'اسم الخدمة', required: true),
    FieldSpec('default_price', 'السعر الافتراضي', type: FT.money),
    FieldSpec(
      'currency_code',
      'العملة',
      type: FT.select,
      optionsSql: 'SELECT code v, code l FROM currencies WHERE active=1',
    ),
  ],
);

class _Center extends ConsumerStatefulWidget {
  const _Center();
  @override
  ConsumerState<_Center> createState() => _CS();
}

class _CS extends ConsumerState<_Center> {
  final name = TextEditingController(),
      phone = TextEditingController(),
      addr = TextEditingController(),
      tax = TextEditingController();
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    final a = ref.read(servicesProvider).accounting;
    () async {
      name.text = await a.setting('center_name');
      phone.text = await a.setting('center_phone');
      addr.text = await a.setting('center_address');
      tax.text = await a.setting('center_tax');
      if (mounted) setState(() => loaded = true);
    }();
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const SizedBox();
    final sv = ref.read(servicesProvider);
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: SingleChildScrollView(
        child: SizedBox(
          width: 520,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TF(name, 'اسم المركز'),
                  gap(),
                  const Text(
                    'ميزان — الإصدار $appVersion '
                    '(قاعدة البيانات v${AppDatabase.currentVersion})',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                  gap(),
                  TF(phone, 'الهاتف'),
                  gap(),
                  TF(addr, 'العنوان'),
                  gap(),
                  TF(tax, 'الرقم الضريبي (اختياري، يظهر في الطباعة)'),
                  gap(),
                  FilledButton(style: Act.save.filled, 
                    onPressed: () => guard(context, () async {
                      sv.session.need('settings:edit');
                      await sv.accounting.setSetting(
                        'center_name',
                        name.text.trim(),
                      );
                      await sv.accounting.setSetting(
                        'center_phone',
                        phone.text.trim(),
                      );
                      await sv.accounting.setSetting(
                        'center_address',
                        addr.text.trim(),
                      );
                      await sv.accounting.setSetting(
                        'center_tax',
                        tax.text.trim(),
                      );
                      await sv.accounting.audit('update', 'settings', 'center');
                      ref
                          .read(centerNameProvider.notifier)
                          .set(name.text.trim());
                    }, ok: 'تم الحفظ'),
                    child: const Text('حفظ'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Currencies extends ConsumerStatefulWidget {
  const _Currencies();
  @override
  ConsumerState<_Currencies> createState() => _CuS();
}

class _CuS extends ConsumerState<_Currencies> {
  int stamp = 0;

  @override
  void initState() {
    super.initState();
  }

  Future<void> _add() async {
    final sv = ref.read(servicesProvider);
    final base = await sv.accounting.baseCurrency();
    final curs = (await sv.db.q(
      'SELECT code FROM currencies WHERE active=1 AND code<>?',
      [base],
    )).map((r) => Opt(r['code']!, '${r['code']}')).toList();
    String cur = curs.firstOrNull?.id as String? ?? 'SYP';
    final v = TextEditingController(), d = TextEditingController(text: today());
    if (!mounted) return;
    final ok = await formDialog(
      context,
      'تحديث سعر الصرف',
      (set) => [
        DD(
          label: 'العملة',
          options: curs,
          value: cur,
          onChanged: (x) => set(() => cur = x as String),
        ),
        TF(
          v,
          CurrencyService.quoteLabel(cur, base).replaceAll('؟', '').trim(),
          num: true,
        ),
        DateF(d, 'التاريخ'),
        const Text(
          'الأسعار تُدخل يدوياً وتُستخدم كافتراضي للمستندات الجديدة، ولا تغيّر المستندات السابقة.',
          style: TextStyle(color: C.muted, fontSize: 12),
        ),
      ],
      () async {
        sv.session.need('settings:edit');
        await sv.currency.setRate(
          cur,
          CurrencyService.rateFromQuote(cur, base, Fx.parse(v.text, Fx.mScale)),
          d.text,
        );
      },
    );
    if (ok) setState(() => stamp++);
  }

  Future<void> _editRate(DRow r) async {
    final sv = ref.read(servicesProvider);
    final base = await sv.accounting.baseCurrency();
    final c = r['currency_code'] as String;
    final v = TextEditingController(),
        d = TextEditingController(text: r['date'] as String);
    if (!mounted) return;
    final ok = await formDialog(
      context,
      'تعديل سعر $c',
      (_) => [
        TF(
          v,
          CurrencyService.quoteLabel(c, base).replaceAll('؟', '').trim(),
          num: true,
          autofocus: true,
        ),
        DateF(d, 'التاريخ'),
      ],
      () async {
        sv.session.need('settings:edit');
        await sv.currency.updateRate(
          r['id'] as int,
          CurrencyService.rateFromQuote(c, base, Fx.parse(v.text, Fx.mScale)),
          d.text,
        );
      },
    );
    if (ok) setState(() => stamp++);
  }

  Future<void> _deleteRate(DRow r) async {
    if (!await confirm(
      context,
      'حذف سعر ${r['currency_code']} بتاريخ ${r['date']}؟',
      yes: 'حذف',
    )) {
      return;
    }
    if (!mounted) return;
    final sv = ref.read(servicesProvider);
    if (await guard(context, () async {
      sv.session.need('settings:edit');
      await sv.currency.deleteRate(r['id'] as int);
    }, ok: 'تم الحذف')) {
      setState(() => stamp++);
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: MasterScreen(
          const MasterConfig(
            title: 'عملة',
            table: 'currencies',
            module: 'settings',
            keyCol: 'code',
            orderBy: 'code',
            searchCols: ['code', 'name'],
            cols: [
              Col('الرمز', 'code'),
              Col('الاسم', 'name', flex: 2),
              Col('العلامة', 'symbol'),
              Col('الخانات العشرية', 'decimals', type: CT.int_),
              Col('محاسبية', 'is_base', type: CT.bool_),
            ],
            fields: [
              FieldSpec('code', 'رمز العملة', required: true, lockOnEdit: true),
              FieldSpec('name', 'الاسم', required: true),
              FieldSpec('symbol', 'العلامة', required: true),
              FieldSpec('decimals', 'الخانات العشرية', type: FT.int_, def: 2),
            ],
          ),
        ),
      ),
      gap(12),
      Expanded(
        child: Column(
          children: [
            pageTitle(
              'أسعار الصرف',
              actions: [
                FilledButton.icon(style: Act.add.filled, 
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('سعر جديد'),
                ),
              ],
            ),
            Expanded(
              child: PagedBox(
                upward: true,
                query: ref.read(servicesProvider).db.q,
                sql:
                    'SELECT *, shown_rate(rate_to_base) rate_h FROM exchange_rates ORDER BY date DESC,id DESC',
                stamp: stamp,
                builder: (_, rows) => DataGrid(
                  menu: [
                    if (ref.read(sessionProvider)!.can('settings:edit')) ...[
                      MenuAct('تعديل', _editRate, icon: Icons.edit_outlined),
                      MenuAct('حذف', _deleteRate, icon: Icons.delete_outline),
                    ],
                  ],
                  copyModule: 'settings',
                  cols: [
                    const Col('التاريخ', 'date'),
                    const Col('العملة', 'currency_code'),
                    Col('السعر (بالعملة المحاسبية)', 'rate_h'),
                  ],
                  rows: rows,
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _System extends ConsumerStatefulWidget {
  const _System();
  @override
  ConsumerState<_System> createState() => _SS();
}

class _SS extends ConsumerState<_System> {
  String closed = '';
  List<String> checks = [];
  List<DRow> exceptions = [];
  final date = TextEditingController(text: today());

  @override
  void initState() {
    super.initState();
    ref
        .read(servicesProvider)
        .accounting
        .setting('closed_through')
        .then((v) => mounted ? setState(() => closed = v) : null);
    _loadExceptions();
  }

  Future<void> _loadExceptions() async {
    final rows = await ref.read(servicesProvider).integrity.openExceptions();
    if (mounted) setState(() => exceptions = rows);
  }

  Future<void> _resolve(DRow e) async {
    final c = TextEditingController(), doc = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: const Text('معالجة استثناء ترحيل'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${e['kind']} — ${e['ref']}\n${e['detail']}'),
              const SizedBox(height: 8),
              TextField(
                controller: c,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'ما الذي تمت مراجعته/معالجته؟ (إلزامي)',
                ),
              ),
              TextField(
                controller: doc,
                decoration: const InputDecoration(
                  labelText: 'رقم مستند التصحيح (للمعالجة النهائية)',
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'هذا الإجراء يوثّق المراجعة فقط ولا ينشئ قيوداً؛ التصحيح يتم بمستند مرتجع أو جرد معتمد.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(dc),
            child: const Text('إلغاء'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(dc, false),
            child: const Text('تمت المراجعة فقط'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dc, true),
            child: const Text('تأكيد المعالجة'),
          ),
        ],
      ),
    );
    if (ok == null || !mounted) return;
    await guard(context, () async {
      final integrity = ref.read(servicesProvider).integrity;
      ok
          ? await integrity.resolveException(
              e['id'] as int,
              c.text,
              docRef: doc.text,
            )
          : await integrity.reviewException(e['id'] as int, c.text);
      await _loadExceptions();
    }, ok: 'تم توثيق المعالجة');
  }

  Future<void> _check() async {
    final sv = ref.read(servicesProvider);
    await guard(context, () async {
      final out = <String>[];
      for (final r in await sv.integrity.run()) {
        out.add('${r.ok ? 'سليم' : 'خلل'}: ${r.title}');
        for (final d in r.details) {
          out.add('    • $d');
        }
      }
      if (mounted) setState(() => checks = out);
    });
  }

  @override
  Widget build(BuildContext context) {
    final sv = ref.read(servicesProvider);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const MaintenanceCard(),
          gap(),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'إغلاق الفترات المالية',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: C.primary,
                    ),
                  ),
                  Text(
                    closed.isEmpty
                        ? 'لا توجد فترة مغلقة'
                        : 'مغلق حتى: $closed (لا يُسمح بالترحيل بتواريخ ضمن الفترة المغلقة؛ التاريخ يبقى محفوظاً ولا يُحذف)',
                  ),
                  gap(),
                  Row(
                    children: [
                      SizedBox(
                        width: 170,
                        child: DateF(date, 'إغلاق حتى تاريخ'),
                      ),
                      gap(),
                      FilledButton(
                        onPressed: () async {
                          if (!await confirm(
                            context,
                            'إغلاق كل الفترات حتى ${date.text}؟ لن يمكن الترحيل بتواريخ ضمنها.',
                          ))
                            return;
                          if (!context.mounted) return;
                          await guard(context, () async {
                            try {
                              await sv.accounting.closePeriod(date.text);
                            } on OpenBalancesException catch (e) {
                              if (!context.mounted ||
                                  !await confirm(
                                    context,
                                    '${e.message}\n\nهل هذه الأرصدة صحيحة ومبررة تشغيلياً؟ سيُسجَّل تأكيدك في سجل التدقيق.',
                                  )) {
                                return;
                              }
                              await sv.accounting.closePeriod(
                                date.text,
                                acknowledgeOpen: true,
                              );
                            }
                            setState(() => closed = date.text);
                          }, ok: 'تم إغلاق الفترة');
                        },
                        child: const Text('إغلاق الفترة'),
                      ),
                      gap(),
                      OutlinedButton(
                        onPressed: () async {
                          final year = int.tryParse(date.text.split('-').first);
                          if (year == null) return;
                          await closeYear(context, sv, year);
                          final now = await sv.accounting.setting(
                            'closed_through',
                          );
                          if (mounted) setState(() => closed = now);
                        },
                        child: const Text('إقفال السنة'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          gap(),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        'فحص سلامة النظام',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: C.primary,
                        ),
                      ),
                      gap(),
                      BusyButton(
                        kind: BusyKind.outlined,
                        onPressed: _check,
                        label: 'تشغيل الفحص',
                      ),
                    ],
                  ),
                  gap(),
                  for (final c in checks)
                    Text(
                      c,
                      style: TextStyle(
                        color: c.startsWith('سليم') ? C.success : C.danger,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  if (exceptions.isNotEmpty) ...[
                    gap(),
                    const Text(
                      'استثناءات مفتوحة (ترحيل/بيانات قديمة)',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: C.primary,
                      ),
                    ),
                    for (final e in exceptions)
                      ListTile(
                        dense: true,
                        title: Text('${e['kind']} — ${e['ref']}'),
                        subtitle: Text('${e['detail']}'),
                        trailing: TextButton(
                          onPressed: () => _resolve(e),
                          child: const Text('تمت المراجعة'),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          gap(),
          const Text(
            'سياسة تعديل المستندات: التعديل يغيّر المستند نفسه ويبقى برقمه، وتُحفظ القيم السابقة في سجل التدقيق. الإلغاء يكون بقيد عكسي موثق. التكلفة تُثبَّت عند الترحيل (متوسط مرجح متحرك) ولا يُعاد احتسابها للماضي إلا عند تعديل فاتورة شراء، فتُعاد تكلفة وأرباح المبيعات التي بعدها.',
            style: TextStyle(color: C.muted),
          ),
        ],
      ),
    );
  }
}

class _Audit extends ConsumerWidget {
  const _Audit();
  @override
  Widget build(BuildContext context, WidgetRef ref) => PagedBox(
    upward: true,
    query: ref.read(servicesProvider).db.q,
    sql: auditSql,
    builder: (ctx, raw) {
      final rows = auditRows(raw);
      return DataGrid(
        copyModule: 'settings',
        onOpen: (r) => showAuditDetail(ctx, r),
        cols: [
          const Col('الوقت', 'ts_h', flex: 2),
          const Col('المستخدم', 'username'),
          const Col('العملية', 'act_h'),
          const Col('على', 'ent_h'),
          const Col('رقم', 'entity_id'),
          Col('التفاصيل', 'new_data', flex: 5, fmt: _details),
        ],
        rows: rows,
      );
    },
  );
}

String _details(DRow r) => humanize(r['new_data'] as String?);
