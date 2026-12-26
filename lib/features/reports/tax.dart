// Syrian income tax on a year's profit. All amounts are new Syrian pounds
// (100 old = 1 new since 2026) in the program's money scale.
import '../../core/fixed.dart';
import '../../core/services.dart';

int _lira(int whole) => whole * Fx.mScale;

/// What the tax is computed on.
class TaxBasis {
  const TaxBasis._(
    this.id,
    this.label,
    this.defaultExempt,
    this.bands,
    this.donationCap,
    this.family,
  );

  /// Law 24/2003 as amended by decree 30/2023: a natural person or partnership
  /// pays rising rates on the profit above the exempt amount.
  const TaxBasis.person()
    : this._(
        'person',
        'القانون 24 لعام 2003 - تاجر فرد',
        30000,
        const [
          (100000, 10),
          (300000, 14),
          (1000000, 18),
          (5000000, 22),
          (null, 25),
        ],
        4,
        false,
      );

  /// The same law: a company pays one rate on the whole profit.
  const TaxBasis.company()
    : this._(
        'company',
        'القانون 24 لعام 2003 - شركة محدودة المسؤولية',
        0,
        const [(null, 20)],
        4,
        false,
      );

  /// The draft law published in September 2025 (not enacted when this was
  /// written): 15% for trade above 600,000, with family exemptions.
  const TaxBasis.draft()
    : this._(
        'draft',
        'مشروع قانون ضريبة الدخل 2025 - تجارة',
        600000,
        const [(null, 15)],
        25,
        true,
      );

  static const all = [TaxBasis.person(), TaxBasis.company(), TaxBasis.draft()];
  static TaxBasis of(String id) =>
      all.firstWhere((b) => b.id == id, orElse: () => const TaxBasis.person());

  final String id, label;

  /// Whole pounds.
  final int defaultExempt;

  /// Upper bound in whole pounds (null: no bound) and percentage.
  final List<(int?, int)> bands;

  /// Donations accepted, as a percentage of the profit.
  final int donationCap;
  final bool family;
}

class TaxResult {
  TaxResult({
    required this.disallowed,
    required this.hospitalityExcess,
    required this.depreciation,
    required this.exemptIncome,
    required this.losses,
    required this.donations,
    required this.profit,
    required this.exempt,
    required this.family,
    required this.taxable,
    required this.bands,
    required this.slices,
    required this.tax,
    required this.surcharge,
    required this.prepaid,
    required this.due,
  });
  final int disallowed, hospitalityExcess, depreciation, exemptIncome;
  final int losses, donations, profit, exempt, family, taxable;
  final List<(String, int)> bands;

  /// The same bands as figures: amount, percentage, tax.
  final List<(int, int, int)> slices;
  final int tax, surcharge, prepaid, due;
}

/// [amounts] are the figures the books do not hold, by name. [gross] is the
/// total income, for the ceiling on hospitality (1% of it).
TaxResult computeTax(
  TaxBasis basis,
  int accounting,
  Map<String, int> amounts, {
  int gross = 0,
}) {
  int a(String k) => amounts[k] ?? 0;
  int positive(int v) => v > 0 ? v : 0;
  int least(int x, int y) => x < y ? x : y;
  // the law rounds every figure of tax up to the next new pound
  int up(int v) => v <= 0 ? 0 : (v + Fx.mScale - 1) ~/ Fx.mScale * Fx.mScale;

  final hosp = positive(a('hospitality') - Fx.mulDiv(gross, 1, 100));
  final adjusted =
      accounting +
      a('disallowed') +
      hosp -
      a('depreciation') -
      a('exemptIncome');
  final losses = least(a('losses'), positive(adjusted));
  final exempt = amounts['exempt'] ?? _lira(basis.defaultExempt);
  final family = !basis.family
      ? 0
      : (a('spouse') != 0 ? _lira(60000) : 0) +
            (a('children') != 0 ? _lira(80000) : 0);
  final cap = Fx.mulDiv(
    positive(adjusted - losses - exempt - family),
    basis.donationCap,
    100,
  );
  final donations = least(a('donations'), cap);
  final profit = adjusted - losses - donations;
  final taxable = positive(profit - exempt - family);

  // bands are positions in the profit; taxing starts where the exemption ends
  final start = exempt + family;
  final bands = <(String, int)>[];
  final slices = <(int, int, int)>[];
  var low = 0, tax = 0;
  for (final (bound, rate) in basis.bands) {
    final high = bound == null ? null : _lira(bound);
    final from = low > start ? low : start;
    final to = high == null || profit < high ? profit : high;
    final part = positive(to - from);
    if (part > 0) {
      final t = Fx.mulDiv(part, rate, 100);
      bands.add(('$rate% على ${Fx.fmt(part, Fx.mScale, decimals: 0)}', t));
      slices.add((part, rate, t));
      tax += t;
    }
    if (high != null) low = high;
  }
  tax = up(tax);
  final surcharge = up(Fx.mulDiv(tax, a('surcharge'), 100 * Fx.mScale));
  return TaxResult(
    disallowed: a('disallowed'),
    hospitalityExcess: hosp,
    depreciation: a('depreciation'),
    exemptIncome: a('exemptIncome'),
    losses: losses,
    donations: donations,
    profit: profit,
    exempt: least(exempt, positive(profit)),
    family: least(family, positive(profit - exempt)),
    taxable: taxable,
    bands: bands,
    slices: slices,
    tax: tax,
    surcharge: surcharge,
    prepaid: a('prepaid'),
    due: tax + surcharge - a('prepaid'),
  );
}

/// What the user told us about the taxpayer and the year, kept in settings.
class TaxForm {
  TaxForm(this.basis, this.rate, this.amounts, this.taxpayer);
  final TaxBasis basis;

  /// Pounds per unit of the base currency, money scale; 0 when not entered.
  final int rate;
  final Map<String, int> amounts;
  final List<String> taxpayer;

  static const amountKeys = {
    'disallowed': 'نفقات غير مقبولة (شخصية، رأسمالية، غرامات، ضرائب)',
    'hospitality': 'إجمالي نفقات الضيافة خلال السنة',
    'depreciation': 'استهلاكات غير مسجلة في الدفاتر',
    'exemptIncome': 'إيرادات معفاة (صادرات، نشاط زراعي…)',
    'losses': 'خسائر مدورة من السنوات الخمس السابقة',
    'donations': 'تبرعات لجهات معتمدة',
    'surcharge': 'إضافات على الضريبة (نسبة %، مثل الإدارة المحلية)',
    'prepaid': 'سلف ودفعات ضريبية مسددة',
  };

  static const taxpayerKeys = {
    'name': 'اسم المكلف',
    'number': 'الرقم الضريبي',
    'cr': 'السجل التجاري',
    'activity': 'طبيعة النشاط',
    'address': 'العنوان',
    'accountant': 'المحاسب القانوني',
  };

  static Future<TaxForm> load(Services sv, int year) async {
    Future<String> get(String k) => sv.accounting.setting('tax.$year.$k');
    final basis = TaxBasis.of(await get('basis'));
    final base = await sv.accounting.baseCurrency();
    final rate = base == 'SYP'
        ? Fx.mScale
        : Fx.tryParse(await get('rate'), Fx.mScale) ?? 0;
    final amounts = <String, int>{};
    for (final k in [...amountKeys.keys, 'exempt', 'spouse', 'children']) {
      final raw = await get(k);
      // an empty field means "not said", not zero
      final v = raw.isEmpty ? null : Fx.tryParse(raw, Fx.mScale);
      if (v != null) amounts[k] = v;
    }
    final who = <String>[];
    for (final e in taxpayerKeys.entries) {
      var v = await sv.accounting.setting('tax.${e.key}');
      if (v.isEmpty && (e.key == 'name' || e.key == 'address')) {
        v = await sv.accounting.setting('center_${e.key}');
      }
      if (v.isNotEmpty) who.add('${e.value}: $v');
    }
    return TaxForm(basis, rate, amounts, who);
  }
}
