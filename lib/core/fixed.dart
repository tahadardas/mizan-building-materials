/// Fixed-point arithmetic. No `double` is ever used for money or quantities.
/// Money, quantity: scaled by 10^4. Exchange rate: 10^10. Unit factor: 10^8.
/// Every multiplication goes through BigInt and the result is range-checked
/// against signed 64-bit so an overflow can never wrap silently.
library;

class Fx {
  static const int mScale = 10000;
  static const int qScale = 10000;
  static const int rScale = 10000000000;
  static const int fScale = 100000000;

  /// a*b/div rounded half away from zero (BigInt, overflow safe).
  static int mulDiv(int a, int b, int div) {
    final n = BigInt.from(a) * BigInt.from(b);
    final d = BigInt.from(div);
    return _fit(_divRound(n, d));
  }

  /// Splits [total] over [weights] with the Largest Remainder Method: the parts
  /// always sum to [total] exactly and none is negative when total >= 0.
  static List<int> largestRemainder(int total, List<int> weights) {
    final n = weights.length;
    if (n == 0) return [];
    final sum = weights.fold<BigInt>(BigInt.zero, (a, b) => a + BigInt.from(b));
    if (sum == BigInt.zero || total <= 0) {
      final out = List<int>.filled(n, 0);
      out[n - 1] = total;
      return out;
    }
    final t = BigInt.from(total);
    final base = <int>[];
    final rem = <BigInt>[];
    var used = 0;
    for (final w in weights) {
      final num = t * BigInt.from(w);
      final q = (num ~/ sum).toInt();
      base.add(q);
      rem.add(num % sum);
      used += q;
    }
    var left = total - used;
    final order = List<int>.generate(n, (i) => i)
      ..sort((a, b) {
        final c = rem[b].compareTo(rem[a]);
        return c != 0 ? c : a.compareTo(b);
      });
    for (var k = 0; left > 0 && k < n; k++, left--) {
      base[order[k]]++;
    }
    return base;
  }

  static final BigInt _max = BigInt.parse('9223372036854775807');
  static final BigInt _min = BigInt.parse('-9223372036854775808');

  static int _fit(BigInt v) {
    if (v > _max || v < _min) {
      throw ArgumentError('القيمة تتجاوز الحد الأقصى المسموح للأرقام');
    }
    return v.toInt();
  }

  static BigInt _divRound(BigInt n, BigInt d) {
    if (d == BigInt.zero) throw ArgumentError('division by zero');
    final neg = (n < BigInt.zero) != (d < BigInt.zero);
    final an = n.abs(), ad = d.abs();
    final q = (an * BigInt.two + ad) ~/ (ad * BigInt.two);
    return neg ? -q : q;
  }

  /// qty(1e4) * price(1e4) -> money(1e4)
  static int lineTotal(int qty, int price) => mulDiv(qty, price, qScale);

  /// original amount(1e4) * rate(1e6) -> base amount(1e4)
  static int toBase(int orig, int rate) => mulDiv(orig, rate, rScale);

  /// base amount -> original currency amount
  static int fromBase(int base, int rate) => mulDiv(base, rScale, rate);

  /// qty(1e4) * factor(1e8) -> base qty(1e4)
  static int toBaseQty(int qty, int factor) => mulDiv(qty, factor, fScale);

  /// Round a scaled money amount to [decimals] currency decimals.
  static int roundMoney(int v, int decimals) {
    final step = _pow10(4 - decimals);
    if (step <= 1) return v;
    return mulDiv(v, 1, step) * step;
  }

  static int _pow10(int n) {
    var r = 1;
    for (var i = 0; i < n; i++) {
      r *= 10;
    }
    return r;
  }

  /// Parse user text (accepts Arabic-Indic digits, commas) into scaled int.
  /// Arabic-Indic and Persian digits and the Arabic decimal sign as Latin.
  static String latinDigits(String t) => t.split('').map((c) {
    final a = '٠١٢٣٤٥٦٧٨٩'.indexOf(c);
    if (a >= 0) return '$a';
    final p = '۰۱۲۳۴۵۶۷۸۹'.indexOf(c);
    if (p >= 0) return '$p';
    return c == '٫' ? '.' : c;
  }).join();

  static int parse(String? s, int scale) {
    if (s == null) return 0;
    var t = latinDigits(s).trim();
    if (t.isEmpty) return 0;
    const ar = '٠١٢٣٤٥٦٧٨٩';
    // A comma is only accepted as a thousands separator (groups of exactly 3
    // digits); "1,5" is ambiguous and rejected instead of silently becoming 15.
    final norm = t.replaceAll('٬', ',').replaceAll('٫', '.');
    if (norm.contains(',') &&
        !RegExp(r'^-?\d{1,3}(,\d{3})+(\.\d*)?$').hasMatch(_latin(norm))) {
      throw FormatException(
        'فاصلة ملتبسة في القيمة "$s": استخدم النقطة للكسور (مثال 1.5)',
      );
    }
    final sb = StringBuffer();
    for (final ch in t.split('')) {
      final i = ar.indexOf(ch);
      if (i >= 0) {
        sb.write(i);
      } else if (ch == '٫') {
        sb.write('.');
      } else if (ch == ',' || ch == '٬' || ch == ' ' || ch == ' ') {
        continue;
      } else {
        sb.write(ch);
      }
    }
    t = sb.toString();
    final neg = t.startsWith('-');
    if (neg) t = t.substring(1);
    if (!RegExp(r'^\d*\.?\d*$').hasMatch(t) || t == '' || t == '.') {
      throw FormatException('قيمة رقمية غير صحيحة: $s');
    }
    final parts = t.split('.');
    final whole = BigInt.parse(parts[0].isEmpty ? '0' : parts[0]);
    final digits = _digits(scale);
    var frac = parts.length > 1 ? parts[1] : '';
    var roundUp = false;
    if (frac.length > digits) {
      roundUp = frac.codeUnitAt(digits) >= 53;
      frac = frac.substring(0, digits);
    }
    frac = frac.padRight(digits, '0');
    var v =
        whole * BigInt.from(scale) +
        (frac.isEmpty ? BigInt.zero : BigInt.parse(frac));
    if (roundUp) v += BigInt.one;
    final r = _fit(v);
    return neg ? -r : r;
  }

  static String _latin(String t) {
    const ar = '٠١٢٣٤٥٦٧٨٩';
    final sb = StringBuffer();
    for (final ch in t.split('')) {
      final i = ar.indexOf(ch);
      sb.write(i >= 0 ? '$i' : ch);
    }
    return sb.toString();
  }

  static int _digits(int scale) => scale.toString().length - 1;

  static int? tryParse(String? s, int scale) {
    try {
      return parse(s, scale);
    } catch (_) {
      return null;
    }
  }

  /// Format scaled int with thousands separators; trims to [maxDecimals].
  static String fmt(int v, int scale, {int? decimals, bool trim = false}) {
    final digits = _digits(scale);
    final d = decimals ?? digits;
    var x = v;
    if (d < digits) x = mulDiv(v, 1, _pow10(digits - d)) * _pow10(digits - d);
    final neg = x < 0;
    final a = x.abs();
    final whole = a ~/ scale;
    var frac = (a % scale).toString().padLeft(digits, '0').substring(0, d);
    if (trim) frac = frac.replaceFirst(RegExp(r'0+$'), '');
    final ws = whole.toString();
    final sb = StringBuffer();
    for (var i = 0; i < ws.length; i++) {
      if (i > 0 && (ws.length - i) % 3 == 0) sb.write(',');
      sb.write(ws[i]);
    }
    return '${neg ? '-' : ''}$sb${frac.isEmpty ? '' : '.$frac'}';
  }

  static String money(int v, {int decimals = 2}) =>
      fmt(v, mScale, decimals: decimals);
  static String qty(int v) => fmt(v, qScale, decimals: 4, trim: true);
}
