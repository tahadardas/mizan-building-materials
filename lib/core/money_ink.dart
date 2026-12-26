// One rule for the colour of money, on screen, on paper and in Excel: what is
// owed to us or goes out is red, what is owed by us or comes in is green.

const redInk = 0xB91C1C, greenInk = 0x15803D;

/// A balance written with its side: «900 مدين», «له».
final _sided = RegExp(
  '^[0-9\\s.,A-Z\$()\u200e\u200f\u2066-\u2069-]*(مدين|دائن|له|عليه)\u2069?\$',
);

/// The RGB colour of [value] under the column [header], or null for plain ink.
int? moneyInk(String header, String value) {
  final side = _sided.firstMatch(value.trim())?.group(1);
  if (side != null) {
    return side == 'مدين' || side == 'عليه' ? redInk : greenInk;
  }
  // nothing moved: a zero stays plain
  if (!value.contains(RegExp('[1-9]'))) return null;
  final debit = header.contains('مدين'), credit = header.contains('دائن');
  if (debit != credit) return debit ? redInk : greenInk;
  if (header.contains('صادر')) return redInk;
  if (header.contains('وارد') || header.contains('مقبوض')) return greenInk;
  // the columns of the cash flow statement are its two periods
  if (header.contains('→')) {
    return value.contains('-') ? redInk : greenInk;
  }
  return null;
}
