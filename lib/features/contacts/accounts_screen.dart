import 'dart:math' as math;
import '../../app/actions.dart';
import '../reports/report_tools.dart' show asShown;
import '../../core/tafqeet.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/accounting/credit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/view_memory.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/aging.dart';
import '../../core/accounting/receivables.dart';
import '../../core/excavation.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../app/theme.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import '../reports/doc_opener.dart';

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.accounts,
    tabs: [
      ('الزبائن والموردون', _contacts(context, ref)),
      ('كشف حساب (F6)', const StatementView()),
      ('الذمم', const _Receivables()),
    ],
  );

  Widget _contacts(BuildContext context, WidgetRef ref) => MasterScreen(
    MasterConfig(
      title: 'طرف',
      table: 'contacts',
      module: 'contacts',
      sql:
          "SELECT *, CASE WHEN is_customer=1 AND is_supplier=1 THEN 'زبون ومورد' WHEN is_customer=1 THEN 'زبون' ELSE 'مورد' END party_kind FROM contacts",
      orderBy: 'name',
      searchCols: const ['name', 'code', 'phone'],
      cols: [
        const Col('الرمز', 'code'),
        const Col('الاسم', 'name', flex: 3),
        const Col('الهاتف', 'phone', flex: 2),
        const Col('النوع', 'party_kind'),
        const Col('عملة الحساب', 'currency_code'),
        const Col('العنوان', 'address', flex: 2),
      ],
      fields: const [
        FieldSpec('code', 'الرمز (تلقائي إن تُرك فارغاً)'),
        FieldSpec('name', 'الاسم', required: true),
        FieldSpec('phone', 'الهاتف'),
        FieldSpec('address', 'العنوان'),
        FieldSpec(
          'currency_code',
          'عملة الحساب (تظهر بها الفواتير تلقائياً)',
          type: FT.select,
          optionsSql: 'SELECT code v, code l FROM currencies WHERE active=1',
        ),
        FieldSpec('is_customer', 'زبون', type: FT.bool_, def: 1),
        FieldSpec('is_supplier', 'مورد', type: FT.bool_, def: 0),
        FieldSpec(
          'credit_limit',
          'سقف الدين بالعملة المحاسبية (0 = بلا سقف)',
          type: FT.money,
        ),
        FieldSpec('credit_days', 'مهلة السداد بالأيام', type: FT.int_),
        FieldSpec('notes', 'ملاحظات', type: FT.multiline),
      ],
      extra: (ctx, reload) => [
        MenuAct('كشف مطابقة رصيد', (r) async {
          final doc = await ref
              .read(servicesProvider)
              .accounting
              .balanceConfirmation(r['id'] as int, today());
          if (ctx.mounted) await showDocPreview(ctx, doc);
        }, icon: Icons.fact_check_outlined),
        MenuAct('كشف حساب', (r) {
          ref.read(statementTargetProvider.notifier).set(r['id'] as int);
          ref.read(navProvider.notifier).go(Sec.accounts, 1);
        }, icon: Icons.receipt_long),
        MenuAct(
          'رصيد افتتاحي',
          (r) => _opening(ctx, ref, r),
          icon: Icons.account_balance,
        ),
      ],
    ),
  );

  Future<void> _opening(BuildContext ctx, WidgetRef ref, DRow r) async {
    final sv = ref.read(servicesProvider);
    // one already recorded is shown for editing, under its own date
    final old = await sv.db.q1(
      "SELECT date FROM journal_entries WHERE source_type='opening_contact' AND source_id=?",
      [r['id']],
    );
    var remove = false;
    final curs = await sv.db.q('SELECT code FROM currencies WHERE active=1');
    final base = await sv.accounting.baseCurrency();
    final rec = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    final pay = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    final rates = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    for (final c in curs) {
      final rt = await sv.currency.latestRate(c['code'] as String);
      rates[c['code'] as String]!.text = rt == null
          ? ''
          : Fx.fmt(rt, Fx.rScale, trim: true).replaceAll(',', '');
    }
    if (old != null) {
      String money(Object v) => v == 0
          ? ''
          : Fx.fmt(v as int, Fx.mScale, trim: true).replaceAll(',', '');
      for (final o in await sv.db.q(
        'SELECT * FROM contact_openings WHERE contact_id=?',
        [r['id']],
      )) {
        rec[o['currency_code']]?.text = money(o['receivable']!);
        pay[o['currency_code']]?.text = money(o['payable']!);
      }
      for (final l in await sv.db.q(
        "SELECT l.currency_code c,l.rate FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE e.source_type='opening_contact' AND e.source_id=?",
        [r['id']],
      )) {
        rates[l['c']]?.text = Fx.fmt(
          l['rate'] as int,
          Fx.rScale,
          trim: true,
        ).replaceAll(',', '');
      }
    }
    if (!ctx.mounted) return;
    final reason = TextEditingController();
    bool explained(BuildContext c) {
      if (old == null || reason.text.trim().isNotEmpty) return true;
      toast(c, 'اختر سبب التصحيح', error: true);
      return false;
    }
    final ok = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: Text('رصيد افتتاحي: ${r['name']}'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (old != null) ...[ReasonField(reason), gap()],
              for (final cur in rec.keys)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 50,
                        child: Text(
                          cur,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Expanded(
                        child: TF(rec[cur]!, 'مدين (عليه لنا)', num: true),
                      ),
                      gap(6),
                      Expanded(
                        child: TF(pay[cur]!, 'دائن (علينا له)', num: true),
                      ),
                      if (cur != base) ...[
                        gap(6),
                        SizedBox(
                          width: 110,
                          child: TF(rates[cur]!, 'سعر الصرف', num: true),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (old != null)
            TextButton(style: Act.delete.quiet, 
              onPressed: () {
                if (!explained(c)) return;
                remove = true;
                Navigator.pop(c, true);
              },
              child: const Text('حذف الرصيد الافتتاحي'),
            ),
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(style: Act.save.filled, 
            onPressed: () {
              if (explained(c)) Navigator.pop(c, true);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok != true || !ctx.mounted) return;
    await guard(ctx, () async {
      final bal = <String, ({int rate, int receivable, int payable})>{};
      for (final cur in rec.keys) {
        final a = moneyOf(rec[cur]!), b = moneyOf(pay[cur]!);
        if (a == 0 && b == 0) continue;
        final rate = cur == base ? Fx.rScale : rateOf(rates[cur]!);
        if (rate <= 0) throw AppException('أدخل سعر الصرف للعملة $cur');
        bal[cur] = (rate: rate, receivable: a, payable: b);
      }
      await sv.db.transaction(() async {
        if (old != null) {
          await sv.treasury.removeOpening(
            'opening_contact',
            r['id'] as int,
            reason: reason.text,
          );
        }
        if (!remove) {
          await sv.treasury.openContact(
            r['id'] as int,
            bal,
            (old?['date'] as String?) ?? today(),
          );
        }
      });
    }, ok: remove ? 'تم حذف الرصيد الافتتاحي' : 'تم حفظ الرصيد الافتتاحي');
  }
}

class StatementTarget extends Notifier<int?> {
  @override
  int? build() => null;
  void set(int? v) => state = v;
}

final statementTargetProvider = NotifierProvider<StatementTarget, int?>(
  StatementTarget.new,
);

class StatementView extends ConsumerStatefulWidget {
  const StatementView({super.key});
  @override
  ConsumerState<StatementView> createState() => _SV();
}

class _SV extends ConsumerState<StatementView> {
  List<Opt> contacts = [];
  int? contact;
  String cur = 'USD', account = '1200';
  late final kept = Kept(ref, 'statement');
  late String side = kept.get('side', 'all');

  /// Summary hides the material lines; the balances are the same.
  late bool summary = kept.get('summary', false);
  late bool showAging = kept.get('aging', false);

  /// Off: a movement and its cancellation add to nothing and are left out.
  late bool showUndone = undoneShown(ref);
  int _run_ = 0; // only the latest answer is shown

  late bool showUser = kept.get('user', false);
  final _grid = GridController();

  /// For a party with both sides: '1200', '2100' or 'net'.
  String? role;
  bool hasBoth = false;
  late final from = kept.text('from', '${DateTime.now().year}-01-01'),
      to = kept.text('to', today());
  List<DRow> rows = [];
  // period totals, and the two sides of a party that is customer AND supplier
  int opened = 0, totD = 0, totC = 0, closing = 0, owesUs = 0, weOwe = 0;
  String name = '', code = '';
  Aging? aging;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final sv = ref.read(servicesProvider);
    contacts =
        (await sv.db.q('SELECT id,name,code,phone FROM contacts ORDER BY name'))
            .map(
              (r) => Opt(
                r['id']!,
                '${r['name']}',
                null,
                '${r['code']} ${r['phone'] ?? ''}',
              ),
            )
            .toList();
    cur = kept.get('cur', await sv.accounting.baseCurrency());
    contact =
        ref.read(statementTargetProvider) ?? kept.get<int?>('contact', null);
    if (mounted) setState(() => loaded = true);
    if (contact != null) _run();
  }

  /// Every movement of the account (documents settled in cash included), from
  /// the account's own point of view: debit = increases what they owe us,
  /// credit = decreases it. Balance > 0: they owe us; < 0: we owe them.
  Future<void> _run() async {
    final mine = ++_run_;
    kept
      ..set('contact', contact)
      ..set('cur', cur)
      ..set('side', side)
      ..set('summary', summary)
      ..set('aging', showAging)
      ..set('user', showUser);
    // one choice for every statement
    ref.read(viewMemoryProvider)['statements.undone'] = showUndone;
    if (contact == null) return;
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    final c = await db.q1('SELECT * FROM contacts WHERE id=?', [contact]);
    final ids = {
      '1200': await sv.accounting.accountId('1200'),
      '2100': await sv.accounting.accountId('2100'),
    };
    // a party with both sides gets each statement on its own, plus the net
    final used = {
      for (final r in await db.q(
        'SELECT DISTINCT account_id a FROM journal_lines WHERE contact_id=? AND account_id IN (?,?) AND currency_code=?',
        [contact, ids['1200'], ids['2100'], cur],
      ))
        r['a'] as int,
    };
    final customer = c?['is_customer'] == 1, supplier = c?['is_supplier'] == 1;
    final both =
        (customer && supplier) ||
        used.length > 1 ||
        (customer && used.contains(ids['2100'])) ||
        (supplier && !customer && used.contains(ids['1200']));
    final primary = customer || !supplier ? '1200' : '2100';
    final view = both ? (role ?? primary) : 'net';
    account = view == 'net' ? primary : view;
    final wanted = view == 'net' ? ids.values.toList() : [ids[view]!];
    final marks = List.filled(wanted.length, '?').join(',');

    // The journal is the source: what was posted stays where it was posted,
    // and a later cancellation or correction appears on its own date.
    // Documents only name the rows and supply their details.
    final lines = await db.q(
      'SELECT entry_id e, memo, debit_orig d, credit_orig c FROM journal_lines WHERE contact_id=? AND currency_code=? AND account_id IN ($marks) ORDER BY entry_id,id',
      [contact, cur, ...wanted],
    );
    final byEntry = <int, List<DRow>>{};
    for (final l in lines) {
      byEntry.putIfAbsent(l['e'] as int, () => []).add(l);
    }
    final side1200 = view != '2100', side2100 = view != '1200';
    // documents settled wholly in cash never touch the party account; they are
    // still listed, as two amounts that cancel out
    final entries = await db.q(
      'SELECT e.id,e.date,e.source_type st,e.source_id sid,e.kind,e.description,'
      '(SELECT full_name FROM users u WHERE u.id=e.created_by) who,'
      'i.doc_type,i.fiscal_year iy,i.number inum,i.paid ipaid,i.remaining irem,i.contact_id icontact,i.currency_code icur,'
      'v.voucher_type,v.fiscal_year vy,v.number vnum,v.description vdesc,'
      'r.fiscal_year ry,r.number rnum,r.total rtotal,r.paid rpaid,r.hours,r.notes rnotes,r.hour_rate,r.contact_id rcontact,r.currency_code rcur '
      'FROM journal_entries e '
      "LEFT JOIN invoices i ON e.source_type='invoice' AND i.id=e.source_id "
      "LEFT JOIN vouchers v ON e.source_type='voucher' AND v.id=e.source_id "
      "LEFT JOIN equipment_rentals r ON e.source_type='rental' AND r.id=e.source_id "
      'WHERE e.date<=? AND (e.id IN (SELECT entry_id FROM journal_lines WHERE contact_id=? AND currency_code=? AND account_id IN ($marks)) '
      'OR (i.contact_id=? AND i.currency_code=?) OR (r.contact_id=? AND r.currency_code=?)) '
      'ORDER BY e.date,e.id',
      [to.text, contact, cur, ...wanted, contact, cur, contact, cur],
    );

    final all = <DRow>[];
    void add(
      DRow e,
      String kind,
      String no,
      String desc,
      int d,
      int cr,
      String ref, [
      List<DRow> items = const [],
    ]) {
      if (d == 0 && cr == 0) return;
      all.add({
        'items': items,
        'who': e['who'],
        'date': e['date'],
        'kind': kind,
        'docno': no,
        'description': desc,
        'd': d,
        'c': cr,
        'ref': ref,
      });
    }

    // documents whose cancellation also falls in the period: the pair adds to
    // nothing, so neither line is worth reading
    // one cancelled from an earlier period stays visible: the opening balance
    // holds the original, and the reversal is what closed it
    final began = <String, String>{};
    for (final e in entries) {
      if (e['kind'] != 'reversal') {
        began.putIfAbsent('${e['st']}:${e['sid']}', () => '${e['date']}');
      }
    }
    final undone = {
      for (final e in entries)
        if (e['kind'] == 'reversal' &&
            !((began['${e['st']}:${e['sid']}'] ?? '').compareTo(from.text) <
                    0 &&
                '${e['date']}'.compareTo(from.text) >= 0))
          '${e['st']}:${e['sid']}',
    };
    final session = sv.session!;
    for (final e in entries) {
      if (!showUndone && undone.contains('${e['st']}:${e['sid']}')) continue;
      final st = e['st'] as String;
      final ref = '$st:${e['sid']}';
      final undo = e['kind'] == 'reversal';
      final own = byEntry[e['id']] ?? const <DRow>[];
      int sum(Iterable<DRow> ls, String k) =>
          ls.fold(0, (a, l) => a + (l[k] as int));
      // inbound transport owed to this party is its own row
      final carriage = own.where((l) => l['memo'] == 'أجرة نقل').toList();
      final main = own.where((l) => l['memo'] != 'أجرة نقل').toList();
      final d = sum(main, 'd'), cr = sum(main, 'c');

      // a document's two amounts: what it was worth and what was paid at once;
      // used only when their difference is exactly what the journal says
      bool pair(
        String kind,
        String no,
        String title,
        String cash, {
        required int gross,
        required int paid,
        required bool charge,
        required bool shown,
        List<DRow> items = const [],
      }) {
        if (!shown) return false;
        var g = (charge ? gross : 0, charge ? 0 : gross);
        var p = (charge ? 0 : paid, charge ? paid : 0);
        if (undo) {
          g = (g.$2, g.$1);
          p = (p.$2, p.$1);
        }
        if (g.$1 + p.$1 - g.$2 - p.$2 != d - cr) return false;
        add(e, kind, no, title, g.$1, g.$2, ref, items);
        add(e, kind, no, cash, p.$1, p.$2, ref);
        return true;
      }

      if (st == 'invoice' && e['doc_type'] != null) {
        final t = e['doc_type'] as String;
        final no = '${e['iy']}-${e['inum']}';
        final sales = t.startsWith('sale');
        final title = switch (t) {
          'sale' => 'فاتورة مبيعات',
          'sale_return' => 'مرتجع مبيعات',
          'purchase' => 'فاتورة مشتريات',
          _ => 'مرتجع مشتريات',
        };
        // material, quantity and unit price, for whoever may see that kind of
        // document (purchase prices are costs)
        final show =
            !summary &&
            !undo &&
            (sales
                ? session.can('sales:view')
                : session.can('purchases:view') && session.can('cost.view'));
        final items = show
            ? [
                for (final x in await db.q(
                  "SELECT p.name,COALESCE(NULLIF(u.symbol,''),u.name) unit,i.qty,i.unit_price,i.line_total FROM invoice_items i JOIN products p ON p.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE i.invoice_id=? ORDER BY i.id",
                  [e['sid']],
                ))
                  <String, Object?>{
                    'text':
                        '${x['name']}: ${Fx.qty(x['qty'] as int)} ${x['unit']} × ${fmtMoney(x['unit_price'] as int, cur)} = ${fmtMoney(x['line_total'] as int, cur)}',
                  },
              ]
            : <DRow>[];
        final done = pair(
          t,
          no,
          undo ? '${e['description']} ($title)' : '',
          undo
              ? 'عكس الدفعة النقدية'
              : (t.endsWith('return')
                    ? 'استرداد نقدي للمرتجع'
                    : 'سداد نقدي مع الفاتورة'),
          gross: (e['ipaid'] as int) + (e['irem'] as int),
          paid: e['ipaid'] as int,
          charge: t == 'sale' || t == 'purchase_return',
          shown:
              e['icontact'] == contact &&
              e['icur'] == cur &&
              (sales ? side1200 : side2100),
          items: items,
        );
        if (!done) {
          add(e, t, no, undo ? '${e['description']} ($title)' : '', d, cr, ref);
        }
        add(
          e,
          t,
          no,
          undo ? 'عكس أجرة النقل' : 'أجرة نقل',
          sum(carriage, 'd'),
          sum(carriage, 'c'),
          ref,
        );
      } else if (st == 'rental' && e['rnum'] != null) {
        final no = '${e['ry']}-${e['rnum']}';
        final done = pair(
          'rental',
          no,
          undo ? '${e['description']} (تأجير آلية)' : '',
          undo ? 'عكس الدفعة النقدية' : 'سداد نقدي للتأجير',
          gross: e['rtotal'] as int,
          paid: e['rpaid'] as int,
          charge: true,
          shown: e['rcontact'] == contact && e['rcur'] == cur && side1200,
          items: undo
              ? const []
              : [
                  {
                    'text':
                        '${parseExcavationNote(e['rnotes'] as String?) != null ? 'حفر م³' : 'ساعات تأجير'}: ${Fx.qty(e['hours'] as int)} × ${fmtMoney(e['hour_rate'] as int, cur)} = ${fmtMoney(e['rtotal'] as int, cur)}',
                  },
                ],
        );
        if (!done) add(e, 'rental', no, '${e['description']}', d, cr, ref);
      } else if (st == 'voucher' && e['vnum'] != null) {
        final kind = e['voucher_type'] as String;
        final title = kind == 'receipt'
            ? 'سند قبض'
            : (kind == 'payment' ? 'سند دفع' : '${e['description']}');
        final note = '${e['vdesc'] ?? ''}';
        add(
          e,
          kind,
          '${e['vy']}-${e['vnum']}',
          undo
              ? '${e['description']} ($title)'
              : (kind == 'receipt' || kind == 'payment'
                    ? note
                    : [title, note].where((x) => x.isNotEmpty).join(' - ')),
          d + sum(carriage, 'd'),
          cr + sum(carriage, 'c'),
          ref,
        );
      } else {
        add(
          e,
          'other',
          '',
          '${e['description'] ?? typeLabel(st)}',
          d + sum(carriage, 'd'),
          cr + sum(carriage, 'c'),
          ref,
        );
      }
    }
    var run = 0;
    var open = 0;
    var sumD = 0, sumC = 0;
    final out = <DRow>[];
    for (final r in all) {
      run += (r['d'] as int) - (r['c'] as int);
      if ((r['date'] as String).compareTo(from.text) < 0) {
        open = run;
        continue;
      }
      sumD += r['d'] as int;
      sumC += r['c'] as int;
      if (side == 'd' && (r['d'] as int) == 0) continue;
      if (side == 'c' && (r['c'] as int) == 0) continue;
      final items = summary ? const <DRow>[] : r['items'] as List<DRow>;
      final kind = '${r['kind']}';
      final doc =
          '${_kinds[kind] ?? (kind == 'other' ? '' : typeCode(kind))} ${r['docno']}'
              .trim();
      final money = {'run': run.abs(), 'side': _sideOf(run)};
      final one = items.length == 1 && '${r['description']}'.isEmpty;
      out.add({
        ...r,
        ...money,
        'doc': doc,
        if (one) 'description': items.first['text'],
        if (r['d'] == 0) 'd': null,
        if (r['c'] == 0) 'c': null,
      });
      // detail lines: no money of their own, the same document behind them
      if (!one) {
        for (final it in items) {
          out.add({
            '_sub': true,
            'date': '',
            'kind': r['kind'],
            'doc': '',
            'description': '– ${it['text']}',
            'ref': r['ref'],
          });
        }
      }
    }
    out.insert(0, {
      'date': from.text,
      'kind': '',
      'doc': '',
      'description': 'رصيد سابق',
      'run': open.abs(),
      'side': _sideOf(open),
      'ref': '',
      '_fixed': 'top',
    });
    name = contacts.where((o) => o.id == contact).firstOrNull?.label ?? '';
    code =
        '${(await sv.db.q1('SELECT code FROM contacts WHERE id=?', [contact]))?['code'] ?? ''}';
    final accId = await sv.accounting.accountId(account);
    final ag = await agingFor(
      sv.db,
      accId,
      contact!,
      cur,
      to.text,
      receivable: account == '1200',
    );
    Future<int> side_(String code) async => await sv.db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.contact_id=? AND l.currency_code=? AND e.date<=?',
      [await sv.accounting.accountId(code), contact, cur, to.text],
    );
    final receivable = await side_('1200'), payable = -await side_('2100');
    if (mounted && mine == _run_) {
      setState(() {
        opened = open;
        totD = sumD;
        totC = sumC;
        closing = run;
        owesUs = receivable;
        weOwe = payable;
        hasBoth = both;
        role = both ? view : null;
        rows = out;
        aging = ag;
      });
    }
  }

  static const _kinds = {
    'sale': 'فا-مب',
    'sale_return': 'مر-مب',
    'purchase': 'فا-مش',
    'purchase_return': 'مر-مش',
    'receipt': 'س-ق',
    'payment': 'س-د',
    'rental': 'تأ-آل',
    'other': 'حركة أخرى',
  };

  /// Sales are red, purchases green and vouchers orange, so the statement
  /// reads at a glance. A rental is a sale of the machine's work.
  static Color? _inkOf(Object? kind) => switch (kind) {
    'sale' || 'sale_return' || 'rental' => const Color(0xFFB91C1C),
    'purchase' || 'purchase_return' => const Color(0xFF15803D),
    'receipt' || 'payment' => const Color(0xFFC2410C),
    _ => null,
  };

  static String _sideOf(int v) => v == 0 ? '' : (v > 0 ? 'عليه' : 'له');

  static const _heads = [
    'التاريخ',
    'المستند',
    'البيان',
    'مدين',
    'دائن',
    'الرصيد',
    'له/عليه',
    'المستخدم',
  ];
  static const _keys = [
    'date',
    'doc',
    'description',
    'd',
    'c',
    'run',
    'side',
    'who',
  ];

  List<String> _cells(DRow r) {
    String m(Object? v) => v == null ? '' : fmtMoney(v as int, cur);
    return [
      '${r['date']}',
      '${r['doc']}',
      '${r['description'] ?? ''}',
      m(r['d']),
      m(r['c']),
      m(r['run']),
      '${r['side'] ?? ''}',
      '${r['who'] ?? ''}',
    ];
  }

  DRow get _sum => {
    'date': '',
    'doc': '',
    'description': 'المجموع',
    'd': totD,
    'c': totC,
    'run': closing.abs(),
    'side': _sideOf(closing),
  };

  TableDoc? _doc() {
    final all = _fullDoc();
    return all == null
        ? null
        : asShown(
            all,
            _grid.view,
            index: (c) => _keys.indexOf(c.key),
            cells: _cells,
          );
  }

  TableDoc? _fullDoc() {
    if (rows.isEmpty) return null;
    String m(int v) => fmtMoney(v, cur);
    return TableDoc(
      needs: const {'contacts:view'},
      title: 'كشف حساب: $name',
      seal: (
        type: 'statement',
        ref: '$contact/$account/$cur/${from.text}/${to.text}/$summary/$side',
        number: '',
        year: int.tryParse(to.text.split('-').first) ?? DateTime.now().year,
        body: {
          'party': name,
          'cur': cur,
          'from': from.text,
          'to': to.text,
          'headers': _heads.sublist(0, 7),
          'rows': [for (final r in rows) _cells(r).sublist(0, 7)],
          'closing': _balanceText(closing),
        },
      ),
      fields: {
        'customer.name': '$name',
        'customer.code': code,
        'document.type': 'كشف حساب',
        'document.currency': cur,
        'document.date': to.text,
        'document.words': amountWords(closing.abs(), cur),
        'statement.from': from.text,
        'statement.to': to.text,
        'statement.opening': _balanceText(opened),
        'statement.debit': m(totD),
        'statement.credit': m(totC),
        'statement.closing': _balanceText(closing),
        'user.name': ref.read(sessionProvider)?.fullName ?? '',
      },
      subtitle: [
        ref.read(centerNameProvider) ?? '',
        '${account == '1200' ? 'زبون' : 'مورد'} - العملة $cur - من ${from.text} إلى ${to.text}',
      ].where((x) => x.isNotEmpty).join(' • '),
      // the user's column is last, and left out unless asked for
      headers: _heads.sublist(0, showUser ? 8 : 7),
      numeric: const {3, 4, 5},
      totals: _cells(_sum).sublist(0, showUser ? 8 : 7),
      footer: [
        'الرصيد النهائي: ${_balanceText(closing)}',
        if (owesUs != 0 && weOwe != 0)
          'منه: ذمته كزبون ${m(owesUs)} — ذمتنا له كمورد ${m(weOwe)}',
        if (showAging && aging != null)
          'أعمار الدين حتى ${to.text}: ${[for (var i = 0; i < 5; i++) '${Aging.labels[i]}: ${m(aging!.values[i])}'].join(' | ')} | الإجمالي المستحق: ${m(aging!.total)}',
      ],
      rows: [for (final r in rows) _cells(r).sublist(0, showUser ? 8 : 7)],
    );
  }

  String _balanceText(int v) =>
      '${fmtMoney(v.abs(), cur)} $cur${v == 0
          ? ''
          : v > 0
          ? ' (عليه لنا)'
          : ' (له علينا)'}';

  /// The last line of the statement: who owes whom, in words.
  Widget _totals() => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Wrap(
        spacing: 28,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text.rich(
            TextSpan(
              text: 'الرصيد النهائي: ',
              children: [
                TextSpan(
                  text: _balanceText(closing),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: closing < 0 ? C.danger : C.success,
                  ),
                ),
              ],
            ),
            style: const TextStyle(fontSize: 16),
          ),
          // both sides, so the voucher's "due" figure can be found here
          if (owesUs != 0 && weOwe != 0)
            Text(
              'منه: ذمته كزبون ${fmtMoney(owesUs, cur)} — ذمتنا له كمورد ${fmtMoney(weOwe, cur)}',
              style: const TextStyle(color: C.muted),
            ),
        ],
      ),
    ),
  );

  /// Choices used now and then, kept off the screen until asked for.
  Future<void> _options() async {
    await showDialog<void>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, set) => AlertDialog(
          title: const Text('خيارات الكشف'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DD(
                  label: 'العرض',
                  options: const [
                    Opt('full', 'تفصيلي (مع المواد)'),
                    Opt('short', 'إجمالي (بدون المواد)'),
                  ],
                  value: summary ? 'short' : 'full',
                  onChanged: (v) => set(() => summary = v == 'short'),
                ),
                gap(),
                DD(
                  label: 'الحركات',
                  options: const [
                    Opt('all', 'كل الحركات'),
                    Opt('d', 'المدينة فقط'),
                    Opt('c', 'الدائنة فقط'),
                  ],
                  value: side,
                  onChanged: (v) => set(() => side = v as String),
                ),
                gap(),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار الحركات الملغاة'),
                  subtitle: const Text('القيد الملغى وقيد عكسه'),
                  value: showUndone,
                  onChanged: (v) => set(() => showUndone = v == true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار المستخدم الذي سجّل الحركة'),
                  value: showUser,
                  onChanged: (v) => set(() => showUser = v == true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار أعمار الدين'),
                  value: showAging,
                  onChanged: (v) => set(() => showAging = v == true),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dc),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
    if (mounted) _run();
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    final target = ref.watch(statementTargetProvider);
    if (target != null && target != contact) {
      contact = target;
      role = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
    final page = Column(
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 260,
              child: Picker(
                label: 'الحساب',
                options: contacts,
                value: contact,
                onChanged: (o) async {
                  contact = o?.id as int?;
                  role = null;
                  if (contact != null) {
                    final cc = await ref.read(servicesProvider).db.q1(
                      'SELECT currency_code FROM contacts WHERE id=?',
                      [contact],
                    );
                    final code = cc?['currency_code'] as String?;
                    if (code != null && code.isNotEmpty) cur = code;
                  }
                  _run();
                },
              ),
            ),
            if (hasBoth)
              SizedBox(
                width: 190,
                child: DD(
                  label: 'نوع الكشف',
                  options: const [
                    Opt('1200', 'كشف كزبون'),
                    Opt('2100', 'كشف كمورد'),
                    Opt('net', 'مجمّع (صافٍ)'),
                  ],
                  value: role,
                  onChanged: (v) {
                    role = v as String;
                    _run();
                  },
                ),
              ),
            SizedBox(
              width: 90,
              child: DD(
                label: 'العملة',
                options: const [Opt('USD', 'USD'), Opt('SYP', 'SYP')],
                value: cur,
                onChanged: (v) {
                  cur = v as String;
                  _run();
                },
              ),
            ),
            SizedBox(width: 180, child: DateF(from, 'من', onChanged: _run)),
            SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: _run)),
            OutlinedButton.icon(
              onPressed: _options,
              icon: const Icon(Icons.tune, size: 18),
              label: const Text('خيارات الكشف'),
            ),
            UndoneChip(
              onChanged: () {
                showUndone = undoneShown(ref);
                _run();
              },
            ),
            // a choice that hides movements is never invisible
            if (summary)
              InputChip(
                label: const Text('إجمالي'),
                onDeleted: () {
                  summary = false;
                  _run();
                },
              ),
            if (side != 'all')
              InputChip(
                label: Text(side == 'd' ? 'المدينة فقط' : 'الدائنة فقط'),
                onDeleted: () {
                  side = 'all';
                  _run();
                },
              ),
            ExportBar(doc: _doc, official: _fullDoc),
          ],
        ),
        if (showAging && aging != null && contact != null) ...[
          gap(6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'أعمار الدين:',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              for (var i = 0; i < 5; i++)
                Chip(
                  label: Text(
                    '${Aging.labels[i]}: ${fmtMoney(aging!.values[i], cur)}',
                  ),
                  backgroundColor: i >= 2 && aging!.values[i] > 0
                      ? C.dangerTint
                      : null,
                ),
              Text(
                'المستحق: ${fmtMoney(aging!.total, cur)} $cur',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ],
        gap(),
        Expanded(
          child: DataGrid(
            controller: _grid,
            ruled: true,
            copyModule: 'contacts',
            rowColor: (r) => r['ref'] == '' ? C.stripe : null,
            textColor: (r) => _inkOf(r['kind']),
            onOpen: (r) async {
              final rf = '${r['ref'] ?? ''}';
              if (rf.isEmpty || rf.endsWith(':0')) return;
              if (await openDocument(context, ref, rf, edit: true)) _run();
            },
            // the ledger order: what happened, then its effect and the balance
            cols: [
              const Col('التاريخ', 'date', width: 96),
              const Col('المستند', 'doc', width: 160),
              const Col('البيان', 'description', flex: 3),
              for (final (title, key) in const [
                ('مدين', 'd'),
                ('دائن', 'c'),
                ('الرصيد', 'run'),
              ])
                Col(
                  title,
                  key,
                  type: CT.money,
                  // wide enough for the longest figure: money is never cut
                  width: rows.fold<double>(
                    120,
                    (w, r) => r[key] == null
                        ? w
                        : math.max(
                            w,
                            fmtMoney(r[key] as int, cur).length * 9.5 + 24,
                          ),
                  ),
                  fmt: (r) =>
                      r[key] == null ? '' : fmtMoney(r[key] as int, cur),
                ),
              const Col('له/عليه', 'side', width: 70),
              if (showUser) const Col('المستخدم', 'who', width: 130),
            ],
            footer: rows.isEmpty ? null : _sum,
            rows: rows,
            empty: 'اختر حساباً لعرض الكشف',
          ),
        ),
        if (contact != null && rows.isNotEmpty) _totals(),
      ],
    );
    // a short window scrolls the page rather than squeezing the table away
    return LayoutBuilder(
      builder: (_, box) => box.maxHeight >= 560
          ? page
          : SingleChildScrollView(child: SizedBox(height: 560, child: page)),
    );
  }
}

class _Receivables extends ConsumerStatefulWidget {
  const _Receivables();
  @override
  ConsumerState<_Receivables> createState() => _ReceivablesState();
}

class _ReceivablesState extends ConsumerState<_Receivables> {
  bool suppliers = false;

  @override
  Widget build(BuildContext context) {
    ref.watch(tickProvider);
    return AsyncBox<Dues>(
      future: duesOf(ref.read(servicesProvider).db),
      builder: (_, d) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _card('لك بالسوق', d.ours, C.success),
              _card('عليك للزبائن والموردين', d.theirs, C.danger),
              if (d.wages.isNotEmpty)
                _card('عليك أجور للعمال والسائقين', d.wages, C.danger),
            ],
          ),
          gap(),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('ذمم الزبائن')),
                  ButtonSegment(value: true, label: Text('ذمم الموردين')),
                ],
                selected: {suppliers},
                onSelectionChanged: (v) => setState(() => suppliers = v.first),
              ),
              OutlinedButton.icon(
                onPressed: () => guard(context, () async {
                  final doc = await ref
                      .read(servicesProvider)
                      .accounting
                      .overdue(today());
                  if (context.mounted) await showDocPreview(context, doc);
                }),
                icon: const Icon(Icons.schedule),
                label: const Text('المتأخرون'),
              ),
            ],
          ),
          gap(),
          Expanded(
            child: DataGrid(
              key: ValueKey(suppliers),
              copyModule: 'contacts',
              cols: const [
                Col('الحساب', 'name', flex: 3),
                Col('الهاتف', 'phone', flex: 2),
                Col('العملة', 'cur'),
                Col('لنا عليه', 'ours', type: CT.money, curKey: 'cur'),
                Col('له علينا', 'theirs', type: CT.money, curKey: 'cur'),
              ],
              rows: [
                for (final x in suppliers ? d.suppliers : d.customers)
                  <String, Object?>{
                    'id': x.id,
                    'name': x.name,
                    'phone': x.phone,
                    'cur': x.cur,
                    'ours': x.ours,
                    'theirs': x.theirs,
                  },
              ],
              empty: suppliers ? 'لا ذمم مع الموردين' : 'لا ذمم مع الزبائن',
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(String title, Map<String, int> sums, Color color) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: const TextStyle(color: C.muted)),
          for (final e in sums.isEmpty ? [const MapEntry('', 0)] : sums.entries)
            Text(
              // amount then currency, as everywhere else
              '\u2066${fmtMoney(e.value, e.key.isEmpty ? null : e.key)} ${e.key}\u2069',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
        ],
      ),
    ),
  );
}
