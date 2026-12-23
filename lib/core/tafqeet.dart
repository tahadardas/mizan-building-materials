// An amount in Arabic words, as written on vouchers and invoices.
import 'fixed.dart';

const _ones = [
  '', 'واحد', 'اثنان', 'ثلاثة', 'أربعة', 'خمسة', 'ستة', 'سبعة', 'ثمانية', //
  'تسعة', 'عشرة', 'أحد عشر', 'اثنا عشر', 'ثلاثة عشر', 'أربعة عشر',
  'خمسة عشر', 'ستة عشر', 'سبعة عشر', 'ثمانية عشر', 'تسعة عشر',
];
const _tens = [
  '', '', 'عشرون', 'ثلاثون', 'أربعون', 'خمسون', 'ستون', 'سبعون', 'ثمانون', //
  'تسعون',
];
const _hundreds = [
  '', 'مئة', 'مئتان', 'ثلاثمئة', 'أربعمئة', 'خمسمئة', 'ستمئة', 'سبعمئة', //
  'ثمانمئة', 'تسعمئة',
];

String _under1000(int n) {
  final r = n % 100;
  return [
    if (n >= 100) _hundreds[n ~/ 100],
    if (r > 0 && r < 20) _ones[r],
    if (r >= 20 && r % 10 > 0) _ones[r % 10],
    if (r >= 20) _tens[r ~/ 10],
  ].join(' و');
}

/// One, two, a few (3-10) and many of a scale word.
String? _scale(int n, String one, String two, String few, String many) {
  if (n == 0) return null;
  if (n == 1) return one;
  if (n == 2) return two;
  final r = n % 100;
  return '${numberWords(n)} ${r >= 3 && r <= 10 ? few : (r >= 11 ? many : one)}';
}

String numberWords(int n) {
  if (n == 0) return 'صفر';
  final parts = [
    _scale(n ~/ 1000000000, 'مليار', 'ملياران', 'مليارات', 'ملياراً'),
    _scale(n ~/ 1000000 % 1000, 'مليون', 'مليونان', 'ملايين', 'مليوناً'),
    _scale(n ~/ 1000 % 1000, 'ألف', 'ألفان', 'آلاف', 'ألفاً'),
    if (n % 1000 > 0) _under1000(n % 1000),
  ];
  return parts.whereType<String>().join(' و');
}

const _names = {'USD': 'دولار أمريكي', 'SYP': 'ليرة سورية'};

/// «فقط … لا غير» for a stored money amount.
String amountWords(int amount, String currency) {
  final a = amount.abs();
  final cents = (a % Fx.mScale * 100 + Fx.mScale ~/ 2) ~/ Fx.mScale;
  final whole = a ~/ Fx.mScale + cents ~/ 100;
  final frac = cents % 100;
  return 'فقط ${numberWords(whole)}${frac > 0 ? ' و$frac/100' : ''} ${_names[currency] ?? currency} لا غير';
}
