// Partners: each has a share of the profit and a current account (33xx) in the
// journal. Kept in app_settings and accounts, so the schema does not change.
import 'internal_freight.dart';
import 'dart:convert';

import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

/// 100% in the fixed-point scale of a share.
const fullShare = 100 * Fx.mScale;

/// Taxes and municipal fines: charged to the partners apart from the profit.
const levyAccounts = {'5800': 'الضرائب والرسوم', '5810': 'المخالفات والغرامات'};

class Partner {
  const Partner({
    required this.code,
    required this.name,
    required this.share,
    this.phone = '',
    this.notes = '',
    this.active = true,
  });

  /// Code of the partner's current account; empty before the first save.
  final String code, name, phone, notes;

  /// Percent of the profit, scale 1e4.
  final int share;
  final bool active;

  Map<String, Object?> toJson() => {
    'code': code,
    'name': name,
    'share': share,
    'phone': phone,
    'notes': notes,
    'active': active,
  };

  factory Partner.fromJson(Map<String, dynamic> j) => Partner(
    code: '${j['code']}',
    name: '${j['name']}',
    share: j['share'] as int,
    phone: '${j['phone'] ?? ''}',
    notes: '${j['notes'] ?? ''}',
    active: j['active'] != false,
  );
}

class PartnerDue {
  PartnerDue(this.partner);
  final Partner partner;

  /// Base currency. [profit] is the share of the profit before levies, [levy]
  /// what this partner bears of them, [drawn]/[added] the period's movements on
  /// the current account and [balance] the account itself at the period's end
  /// (positive: the partner put in more than was taken).
  int profit = 0, levy = 0, drawn = 0, added = 0, balance = 0;
  int get net => profit - levy;
}

class PartnerStatement {
  /// Account name and amount, in account order.
  final revenue = <(String, int)>[], expenses = <(String, int)>[];
  int sales = 0, cogs = 0, taxes = 0, fines = 0, unallocated = 0;
  bool equalLevies = true;
  final partners = <PartnerDue>[];

  int get totalRevenue => revenue.fold(0, (a, r) => a + r.$2);
  int get totalExpenses => expenses.fold(0, (a, r) => a + r.$2);
  int get grossProfit => sales - cogs;
  int get levies => taxes + fines;

  /// What the partners divide by their shares.
  int get beforeLevies => totalRevenue - totalExpenses;
  int get netProfit => beforeLevies - levies;

  /// Net profit as a percentage of all revenue (scale 1e4); null without one.
  int? get netMargin =>
      totalRevenue <= 0 ? null : Fx.mulDiv(netProfit, fullShare, totalRevenue);
}

/// The account the approved monthly profit is taken from (equity).
const distributionAccount = '3400';

/// One month's settlement with the partners, in the base currency.
class PartnerMonth {
  PartnerMonth(this.statement);
  final PartnerStatement statement;

  /// Partner account -> what the month's approval entry credited to it.
  final approved = <String, int>{};

  /// Partner account -> its balance today: positive is still owed to them.
  final owed = <String, int>{};

  /// Drawing vouchers of partners dated from the month's start:
  /// (voucher id, number, date, partner account, base value).
  final payments = <(int, String, String, String, int)>[];

  /// Money in the boxes today, what customers owe and what suppliers are owed.
  final boxes = <(String, String, int)>[];
  int cashBase = 0, receivable = 0, payable = 0;

  /// The books of the month moved after it was approved.
  bool get changed =>
      approved.isNotEmpty &&
      statement.partners.any((d) => (approved[d.partner.code] ?? 0) != d.net);
}

/// Splits [total] by [weights] in steps of [step], nothing lost or invented:
/// what rounding leaves goes one step at a time to the largest remainders.
List<int> allocate(int total, List<int> weights, int step) {
  final sum = weights.fold(0, (a, b) => a + b);
  if (sum <= 0) return List.filled(weights.length, 0);
  final sign = total < 0 ? -1 : 1;
  final units = BigInt.from(total.abs() ~/ step);
  final out = List.filled(weights.length, 0);
  final rest = <(BigInt, int)>[];
  var given = BigInt.zero;
  for (var i = 0; i < weights.length; i++) {
    final part = units * BigInt.from(weights[i]);
    final q = part ~/ BigInt.from(sum);
    given += q;
    out[i] = q.toInt() * step;
    rest.add((part % BigInt.from(sum), i));
  }
  rest.sort((a, b) {
    final c = b.$1.compareTo(a.$1);
    return c != 0 ? c : a.$2.compareTo(b.$2);
  });
  var left = (units - given).toInt();
  for (var k = 0; left > 0; k++, left--) {
    out[rest[k].$2] += step;
  }
  // below one step (never for amounts the screens can enter)
  out[rest.first.$2] += total.abs() % step;
  return [for (final v in out) v * sign];
}

class PartnerService {
  PartnerService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  Future<List<Partner>> list() async {
    final text = await acc.setting('partners');
    if (text.isEmpty) return [];
    return [
      for (final j in jsonDecode(text) as List)
        Partner.fromJson(j as Map<String, dynamic>),
    ];
  }

  /// Adds [p] (empty code) or updates it. Returns the account code.
  Future<String> save(Partner p) async {
    session().need('treasury.capital');
    final name = p.name.trim();
    if (name.isEmpty) throw AppException('أدخل اسم الشريك');
    if (p.share < 0 || p.share > fullShare) {
      throw AppException('النسبة بين 0 و 100');
    }
    return db.transaction(() async {
      final all = await list();
      if (all.any((o) => o.code != p.code && o.name == name)) {
        throw AppException('يوجد شريك بهذا الاسم');
      }
      final total = all
          .where((o) => o.active && o.code != p.code)
          .fold(p.active ? p.share : 0, (a, o) => a + o.share);
      if (total > fullShare) {
        throw AppException('مجموع نسب الشركاء يتجاوز 100%');
      }
      var code = p.code;
      if (code.isEmpty) {
        final last = await db.q1(
          "SELECT MAX(CAST(code AS INTEGER)) m FROM accounts WHERE code LIKE '33__'",
        );
        code = '${((last?['m'] as int?) ?? 3300) + 1}';
        if (code.length != 4 || !code.startsWith('33')) {
          throw AppException('بلغ عدد الشركاء الحد الأقصى');
        }
        await db.ins(
          "INSERT INTO accounts(code,name,type,is_system) VALUES(?,?,'equity',0)",
          [code, 'جاري الشريك $name'],
        );
      } else {
        await db.upd('UPDATE accounts SET name=? WHERE code=?', [
          'جاري الشريك $name',
          code,
        ]);
      }
      final saved = Partner(
        code: code,
        name: name,
        share: p.share,
        phone: p.phone.trim(),
        notes: p.notes.trim(),
        active: p.active,
      );
      final next = [
        for (final o in all) o.code == code ? saved : o,
        if (!all.any((o) => o.code == code)) saved,
      ];
      await acc.setSetting('partners', jsonEncode(next));
      await acc.audit(
        p.code.isEmpty ? 'add' : 'edit',
        'partner',
        code,
        newData: saved.toJson(),
      );
      return code;
    });
  }

  Future<bool> equalLevies() async =>
      await acc.setting('partner_levy_split', 'equal') == 'equal';

  Future<void> setEqualLevies(bool equal) async {
    session().need('treasury.capital');
    await acc.setSetting('partner_levy_split', equal ? 'equal' : 'share');
  }

  static (String, String, int) _monthRange(String month) {
    final y = int.parse(month.substring(0, 4));
    final m = int.parse(month.substring(5, 7));
    final last = DateTime.utc(y, m + 1, 0).day;
    return ('$month-01', '$month-$last', y * 100 + m);
  }

  Future<PartnerMonth> month(String month) async {
    final (from, to, key) = _monthRange(month);
    final out = PartnerMonth(await statement(from, to));
    for (final r in await db.q(
      "SELECT a.code,SUM(l.credit_base-l.debit_base) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='profit_share' AND e.source_id=? AND a.code<>? GROUP BY a.code",
      [key, distributionAccount],
    )) {
      out.approved['${r['code']}'] = r['v'] as int;
    }
    final partners = {for (final d in out.statement.partners) d.partner.code};
    for (final code in partners) {
      out.owed[code] = await db.scalarInt(
        'SELECT COALESCE(SUM(l.credit_base-l.debit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
        [code],
      );
    }
    for (final r in await db.q(
      "SELECT v.id,v.fiscal_year,v.number,v.date,a.code,l.debit_base b FROM vouchers v JOIN journal_entries e ON e.source_type='voucher' AND e.source_id=v.id AND e.kind='orig' JOIN journal_lines l ON l.entry_id=e.id JOIN accounts a ON a.id=l.account_id WHERE v.voucher_type='drawing' AND v.status='posted' AND v.number>0 AND l.debit_base>0 AND v.date>=? ORDER BY v.date,v.id",
      [from],
    )) {
      if (!partners.contains(r['code'])) continue;
      out.payments.add((
        r['id'] as int,
        '${r['fiscal_year']}-${r['number']}',
        '${r['date']}',
        '${r['code']}',
        r['b'] as int,
      ));
    }
    for (final r in await db.q(
      "SELECT c.name,c.currency_code cur,COALESCE(SUM(l.debit_orig-l.credit_orig),0) o,COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM cashboxes c LEFT JOIN journal_lines l ON l.cashbox_id=c.id GROUP BY c.id ORDER BY c.id",
    )) {
      out.boxes.add(('${r['name']}', '${r['cur']}', r['o'] as int));
      out.cashBase += r['b'] as int;
    }
    Future<int> total(String code) => db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
      [code],
    );
    out.receivable = await total('1200');
    out.payable = -await total('2100');
    return out;
  }

  /// Credits each partner's current account with their net share of the month,
  /// by one entry dated at its end. Approving again replaces that entry.
  Future<void> distribute(
    String month, {
    String reason = 'إعادة اعتماد التوزيع بعد تغيّر الأرقام',
  }) async {
    session().need('treasury.capital');
    final (from, to, key) = _monthRange(month);
    await db.transaction(() async {
      final s = await statement(from, to);
      if (s.partners.isEmpty) throw AppException('أضف الشركاء أولاً');
      final old = await db.q(
        "SELECT e.date,a.code,l.debit_base d,l.credit_base c FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='profit_share' AND e.source_id=?",
        [key],
      );
      if (old.isNotEmpty) {
        await acc.checkPeriodOpen('${old.first['date']}');
        await acc.supersede(
          'profit_share',
          key,
          why: AccountingService.needReason(reason),
        );
      }
      final total = s.partners.fold<int>(0, (a, d) => a + d.net);
      if (s.partners.every((d) => d.net == 0)) {
        if (old.isEmpty) throw AppException('لا ربح ولا خسارة في هذا الشهر');
        await acc.audit(
          'delete',
          'profit_share',
          key,
          oldData: old,
          newData: {'reason': reason.trim()},
        );
        return;
      }
      if (await db.q1('SELECT 1 FROM accounts WHERE code=?', [
            distributionAccount,
          ]) ==
          null) {
        await db.ins(
          "INSERT INTO accounts(code,name,type,is_system) VALUES(?,'توزيع أرباح الشركاء','equity',1)",
          [distributionAccount],
        );
      }
      final base = await acc.baseCurrency();
      JLine side(String code, int debit) => debit > 0
          ? JLine.dr(code, debit, currency: base)
          : JLine.cr(code, -debit, currency: base);
      final today = DateTime.now().toIso8601String().substring(0, 10);
      await acc.post(
        date: to.compareTo(today) > 0 ? today : to,
        sourceType: 'profit_share',
        sourceId: key,
        description: 'توزيع أرباح شهر $month على الشركاء',
        lines: [
          if (total != 0) side(distributionAccount, total),
          for (final d in s.partners)
            if (d.net != 0) side(d.partner.code, -d.net),
        ],
      );
      await acc.audit(
        old.isEmpty ? 'add' : 'update',
        'profit_share',
        key,
        oldData: old.isEmpty ? null : old,
        newData: {
          for (final d in s.partners) d.partner.code: d.net,
          if (old.isNotEmpty) 'reason': reason.trim(),
        },
      );
    });
  }

  /// Takes a month's approval back: the partners' accounts lose its shares.
  Future<void> undistribute(String month, {required String reason}) async {
    session().need('treasury.capital');
    final why = AccountingService.needReason(reason);
    final (_, _, key) = _monthRange(month);
    await db.transaction(() async {
      final old = await db.q(
        "SELECT e.date,a.code,l.debit_base d,l.credit_base c FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='profit_share' AND e.source_id=?",
        [key],
      );
      if (old.isEmpty) throw AppException('لم يُعتمد توزيع لهذا الشهر');
      await acc.checkPeriodOpen('${old.first['date']}');
      await acc.supersede('profit_share', key, why: why);
      await acc.audit(
        'delete',
        'profit_share',
        key,
        oldData: old,
        newData: {'reason': why},
      );
    });
  }

  Future<PartnerStatement> statement(String from, String to) async {
    final out = PartnerStatement()..equalLevies = await equalLevies();
    final rows = await db.q(
      "SELECT a.code,a.name,a.type,SUM(l.credit_base-l.debit_base) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense') AND e.date BETWEEN ? AND ? GROUP BY a.id HAVING v<>0 ORDER BY a.code",
      [from, to],
    );
    for (final r in rows) {
      final code = '${r['code']}', v = r['v'] as int;
      if (r['type'] == 'revenue') {
        out.revenue.add(('${r['name']}', v));
        if (code == '4100') out.sales = v;
      } else if (code.startsWith('5800')) {
        out.taxes -= v;
      } else if (code.startsWith('5810')) {
        out.fines -= v;
      } else {
        out.expenses.add(('${r['name']}', -v));
        if (code == '5100') out.cogs = -v;
      }
    }
    // the center's own truck has earned nothing on goods not sold yet
    final held = await deferredFreight(db, from, to);
    if (held != 0) out.revenue.add((unrealizedLabel, -held));
    final base = await acc.baseCurrency();
    final cur = await db.q1('SELECT decimals FROM currencies WHERE code=?', [
      base,
    ]);
    var step = 1;
    for (var i = (cur?['decimals'] as int?) ?? 2; i < 4; i++) {
      step *= 10;
    }
    final active = (await list()).where((p) => p.active).toList();
    final shares = [for (final p in active) p.share];
    final open = fullShare - shares.fold<int>(0, (a, b) => a + b);
    final profit = allocate(out.beforeLevies, [...shares, open], step);
    final levy = allocate(
      out.levies,
      out.equalLevies ? List.filled(active.length, 1) : shares,
      step,
    );
    out.unallocated = active.isEmpty ? out.beforeLevies : profit.last;
    for (var i = 0; i < active.length; i++) {
      final due = PartnerDue(active[i])
        ..profit = profit[i]
        ..levy = levy[i];
      final m = await db.q1(
        'SELECT COALESCE(SUM(CASE WHEN e.date>=? AND e.source_type NOT LIKE \'profit_share%\' THEN l.debit_base ELSE 0 END),0) d,COALESCE(SUM(CASE WHEN e.date>=? AND e.source_type NOT LIKE \'profit_share%\' THEN l.credit_base ELSE 0 END),0) c,COALESCE(SUM(l.credit_base-l.debit_base),0) b FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND e.date<=?',
        [from, from, active[i].code, to],
      );
      // a cancelled drawing comes back on the credit side: net the two
      final d = m!['d'] as int, c = m['c'] as int;
      final undone = await db.q1(
        "SELECT COALESCE(SUM(l.debit_base),0) d,COALESCE(SUM(l.credit_base),0) c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND e.kind='reversal' AND e.source_type NOT LIKE 'profit_share%' AND e.date BETWEEN ? AND ?",
        [active[i].code, from, to],
      );
      due
        ..drawn = d - (undone!['d'] as int) - (undone['c'] as int)
        ..added = c - (undone['c'] as int) - (undone['d'] as int)
        ..balance = m['b'] as int;
      out.partners.add(due);
    }
    return out;
  }
}
