import 'fixed.dart';

/// Volume in cubic metres (scale 1e4) of [count] pits of
/// [length] x [width] x [height], all given at scale 1e4. Exact, rounded once.
int excavationVolume(int length, int width, int height, int count) {
  final n =
      BigInt.from(length) *
      BigInt.from(width) *
      BigInt.from(height) *
      BigInt.from(count);
  final d =
      BigInt.from(Fx.qScale) * BigInt.from(Fx.qScale) * BigInt.from(Fx.qScale);
  final half = d ~/ BigInt.two;
  return ((n.abs() + half) ~/ d).toInt() * (n.isNegative ? -1 : 1);
}

const _tag = 'حفر بالمتر المكعب';

String _n(int v) => Fx.fmt(v, Fx.qScale, trim: true).replaceAll(',', '');

/// The line stored with the document so it shows how the quantity was found.
String excavationNote(int l, int w, int h, int count, String rest) {
  final vol = excavationVolume(l, w, h, count);
  final head =
      '$_tag: ${_n(l)} × ${_n(w)} × ${_n(h)} × ${_n(count)} جورة = ${_n(vol)} م³';
  return rest.trim().isEmpty ? head : '$head\n${rest.trim()}';
}

({int length, int width, int height, int count, String rest})?
parseExcavationNote(String? note) {
  if (note == null || !note.startsWith(_tag)) return null;
  final m = RegExp(
    r'^حفر بالمتر المكعب: (\S+) × (\S+) × (\S+) × (\S+) جورة = \S+ م³(?:\n([\s\S]*))?$',
  ).firstMatch(note);
  if (m == null) return null;
  int? p(int i) => Fx.tryParse(m[i], Fx.qScale);
  final a = p(1), b = p(2), c = p(3), e = p(4);
  if (a == null || b == null || c == null || e == null) return null;
  return (length: a, width: b, height: c, count: e, rest: m[5] ?? '');
}
