// What a table is asked to show: sorting, column filters and a search, applied
// either to rows in memory or to the query that fetches them.
import '../fixed.dart';

enum ColKind { text, number, date, status }

/// Spelling differences that must not hide a record: vowel marks, the forms of
/// alef, ya and ta marbuta, Arabic digits and repeated spaces. The stored text
/// is never changed.
String fold(String s) {
  final out = StringBuffer();
  var space = false;
  for (final c in s.runes) {
    // tashkeel, dagger alef, tatweel and the direction marks of the screen
    if (c >= 0x064B && c <= 0x065F ||
        c == 0x0670 ||
        c == 0x0640 ||
        c >= 0x2066 && c <= 0x2069 ||
        c == 0x200E ||
        c == 0x200F) {
      continue;
    }
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x00A0) {
      space = out.isNotEmpty;
      continue;
    }
    if (space) out.write(' ');
    space = false;
    out.writeCharCode(switch (c) {
      0x0623 || 0x0625 || 0x0622 || 0x0671 => 0x0627,
      0x0649 => 0x064A,
      0x0629 => 0x0647,
      >= 0x0660 && <= 0x0669 => c - 0x0660 + 0x30,
      >= 0x06F0 && <= 0x06F9 => c - 0x06F0 + 0x30,
      >= 0x41 && <= 0x5A => c + 32,
      _ => c,
    });
  }
  return out.toString();
}

/// A shown amount or quantity as fixed point (1e4); null when it is not one.
int? shownNumber(String s) {
  final t = fold(s).replaceAll(',', '').replaceAll('٬', '').trim();
  return t.isEmpty ? null : Fx.tryParse(t, Fx.mScale);
}

/// Text order in which 2026-9 comes before 2026-10.
int naturalCompare(String a, String b) {
  final parts = RegExp(r'\d+|\D+');
  final x = parts.allMatches(fold(a)).map((m) => m[0]!).toList();
  final y = parts.allMatches(fold(b)).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final n = int.tryParse(x[i]), m = int.tryParse(y[i]);
    final c = n != null && m != null ? n.compareTo(m) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

int compareCells(Object? a, Object? b) {
  final ea = a == null || a == '', eb = b == null || b == '';
  if (ea || eb) return ea == eb ? 0 : (ea ? -1 : 1);
  if (a is num && b is num) return a.compareTo(b);
  final n = shownNumber('$a'), m = shownNumber('$b');
  if (n != null && m != null) return n.compareTo(m);
  return naturalCompare('$a', '$b');
}

enum Op {
  contains('يحتوي على'),
  notContains('لا يحتوي على'),
  equals('يساوي'),
  notEquals('لا يساوي'),
  starts('يبدأ بـ'),
  ends('ينتهي بـ'),
  empty('فارغ'),
  notEmpty('غير فارغ'),
  gt('أكبر من'),
  lt('أصغر من'),
  gte('أكبر من أو يساوي'),
  lte('أصغر من أو يساوي'),
  between('بين'),
  positive('موجب'),
  negative('سالب'),
  zero('يساوي صفراً'),
  anyOf('من القائمة');

  const Op(this.label);
  final String label;

  bool get needsValue =>
      !const {empty, notEmpty, positive, negative, zero, anyOf}.contains(this);

  static List<Op> of(ColKind k) => switch (k) {
    ColKind.text => const [
      contains,
      notContains,
      equals,
      notEquals,
      starts,
      ends,
      empty,
      notEmpty,
    ],
    ColKind.number => const [
      equals,
      notEquals,
      gt,
      lt,
      gte,
      lte,
      between,
      positive,
      negative,
      zero,
    ],
    ColKind.date => const [equals, between, lt, gt, empty, notEmpty],
    ColKind.status => const [anyOf],
  };
}

/// Ready-made periods, as the first and last day.
Map<String, (String, String)> datePresets(DateTime now) {
  String d(DateTime x) => x.toIso8601String().substring(0, 10);
  DateTime day(int y, int m, int n) => DateTime.utc(y, m, n);
  final today = day(now.year, now.month, now.day);
  // the working week here starts on Saturday
  final week = today.subtract(Duration(days: (today.weekday + 1) % 7));
  final y = now.year, m = now.month;
  return {
    'اليوم': (d(today), d(today)),
    'أمس': (
      d(today.subtract(const Duration(days: 1))),
      d(today.subtract(const Duration(days: 1))),
    ),
    'هذا الأسبوع': (d(week), d(week.add(const Duration(days: 6)))),
    'الأسبوع السابق': (
      d(week.subtract(const Duration(days: 7))),
      d(week.subtract(const Duration(days: 1))),
    ),
    'هذا الشهر': (d(day(y, m, 1)), d(day(y, m + 1, 0))),
    'الشهر السابق': (d(day(y, m - 1, 1)), d(day(y, m, 0))),
    'هذه السنة': ('$y-01-01', '$y-12-31'),
    'السنة السابقة': ('${y - 1}-01-01', '${y - 1}-12-31'),
  };
}

class ColFilter {
  const ColFilter(this.op, {this.a = '', this.b = '', this.any = const {}});
  final Op op;
  final String a, b;

  /// The chosen values of [Op.anyOf].
  final Set<String> any;

  Map<String, Object?> toJson() => {
    'op': op.name,
    if (a.isNotEmpty) 'a': a,
    if (b.isNotEmpty) 'b': b,
    if (any.isNotEmpty) 'any': any.toList(),
  };

  static ColFilter? fromJson(Object? j) {
    if (j is! Map) return null;
    final op = Op.values.asNameMap()[j['op']];
    if (op == null) return null;
    return ColFilter(
      op,
      a: '${j['a'] ?? ''}',
      b: '${j['b'] ?? ''}',
      any: {for (final v in (j['any'] as List? ?? const [])) '$v'},
    );
  }

  String describe(String column) => switch (op) {
    Op.anyOf =>
      '$column: ${any.length > 3 ? '${any.length} قيم' : any.join('، ')}',
    Op.between => '$column من $a إلى $b',
    _ => '$column ${op.label}${op.needsValue ? ' $a' : ''}',
  };

  /// [v] is the stored value; [scale] turns a stored integer into 1e4 units.
  bool test(Object? v, ColKind kind, {int scale = 1}) {
    final text = v == null ? '' : '$v';
    switch (op) {
      case Op.anyOf:
        return any.isEmpty || any.contains(text);
      case Op.empty:
        return text.isEmpty;
      case Op.notEmpty:
        return text.isNotEmpty;
      default:
    }
    if (kind == ColKind.number) {
      final n = v is int ? v * scale : shownNumber(text);
      if (op == Op.positive) return n != null && n > 0;
      if (op == Op.negative) return n != null && n < 0;
      if (op == Op.zero) return n == 0;
      final x = shownNumber(a), y = shownNumber(b);
      if (x == null || (op == Op.between && y == null)) return true;
      if (n == null) return op == Op.notEquals;
      return switch (op) {
        Op.equals => n == x,
        Op.notEquals => n != x,
        Op.gt => n > x,
        Op.lt => n < x,
        Op.gte => n >= x,
        Op.lte => n <= x,
        Op.between => n >= x && n <= y!,
        _ => true,
      };
    }
    if (kind == ColKind.date) {
      final d = text.length > 10 ? text.substring(0, 10) : text;
      if (a.isEmpty) return true;
      return switch (op) {
        Op.equals => d == a,
        Op.gt => d.compareTo(a) > 0,
        Op.lt => d.isNotEmpty && d.compareTo(a) < 0,
        Op.between => d.compareTo(a) >= 0 && (b.isEmpty || d.compareTo(b) <= 0),
        _ => true,
      };
    }
    final t = fold(text), x = fold(a);
    return switch (op) {
      Op.contains => t.contains(x),
      Op.notContains => x.isEmpty || !t.contains(x),
      Op.equals => t == x,
      Op.notEquals => t != x,
      Op.starts => t.startsWith(x),
      Op.ends => t.endsWith(x),
      _ => true,
    };
  }

  /// The same test as a WHERE condition on the column [col] (already quoted),
  /// or null when the filter has nothing to compare with yet.
  (String, List<Object?>)? sql(String col, ColKind kind, {int scale = 1}) {
    final text = "COALESCE(CAST($col AS TEXT),'')";
    switch (op) {
      case Op.anyOf:
        if (any.isEmpty) return null;
        return (
          '$text IN (${List.filled(any.length, '?').join(',')})',
          [...any],
        );
      case Op.empty:
        return ("$text=''", const []);
      case Op.notEmpty:
        return ("$text<>''", const []);
      default:
    }
    if (kind == ColKind.number) {
      if (op == Op.positive) return ('$col>0', const []);
      if (op == Op.negative) return ('$col<0', const []);
      if (op == Op.zero) return ('$col=0', const []);
      final x = shownNumber(a), y = shownNumber(b);
      if (x == null || (op == Op.between && y == null)) return null;
      // stored value times scale is in 1e4 units, as what was typed
      final n = scale == 1 ? col : '$col*$scale';
      return switch (op) {
        Op.equals => ('$n=?', [x]),
        Op.notEquals => ('$n IS NOT ?', [x]),
        Op.gt => ('$n>?', [x]),
        Op.lt => ('$n<?', [x]),
        Op.gte => ('$n>=?', [x]),
        Op.lte => ('$n<=?', [x]),
        Op.between => ('$n BETWEEN ? AND ?', [x, y]),
        _ => null,
      };
    }
    if (kind == ColKind.date) {
      if (a.isEmpty) return null;
      final d = 'substr($text,1,10)';
      return switch (op) {
        Op.equals => ('$d=?', [a]),
        Op.gt => ('$d>?', [a]),
        Op.lt => ("$d<? AND $text<>''", [a]),
        Op.between =>
          b.isEmpty ? ('$d>=?', [a]) : ('$d BETWEEN ? AND ?', [a, b]),
        _ => null,
      };
    }
    final t = 'fold($col)', x = fold(a);
    if (x.isEmpty && op != Op.equals && op != Op.notEquals) return null;
    return switch (op) {
      Op.contains => ('instr($t,?)>0', [x]),
      Op.notContains => ('instr($t,?)=0', [x]),
      Op.equals => ('$t=?', [x]),
      Op.notEquals => ('$t<>?', [x]),
      Op.starts => ('instr($t,?)=1', [x]),
      Op.ends => ('substr($t,-length(?))=?', [x, x]),
      _ => null,
    };
  }
}

class GridSort {
  const GridSort(this.key, {this.desc = false});
  final String key;
  final bool desc;
}

/// A CASE giving a stored code the word the table shows for it, so that the
/// word is what is searched and filtered.
String sqlWords(String column, Map<String, String> words) =>
    'CASE $column ${words.entries.map((e) => "WHEN '${e.key}' THEN '${e.value}'").join(' ')} ELSE $column END';

/// How one column is read by sorting and filtering.
typedef GridColumn = ({ColKind kind, int scale, List<String> sortBy});

class GridModel {
  final List<GridSort> sorts = [];
  final Map<String, ColFilter> filters = {};
  String search = '';

  bool get filtering => filters.isNotEmpty || search.trim().isNotEmpty;
  bool get active => filtering || sorts.isNotEmpty;

  /// A click: ascending, descending, then the default order again. With
  /// [add], the column joins the ones already sorted by.
  void cycleSort(String key, {bool add = false}) {
    final i = sorts.indexWhere((s) => s.key == key);
    final was = i < 0 ? null : sorts[i];
    final next = was == null
        ? GridSort(key)
        : (was.desc ? null : GridSort(key, desc: true));
    if (!add) {
      sorts.clear();
      if (next != null) sorts.add(next);
    } else if (next == null) {
      sorts.removeAt(i);
    } else if (i < 0) {
      sorts.add(next);
    } else {
      sorts[i] = next;
    }
  }

  /// Rows that pass, in the asked order; equal rows keep their places.
  List<T> apply<T>(
    List<T> rows,
    Object? Function(T row, String key) value,
    Map<String, GridColumn> columns,
    String Function(T row) searchText,
  ) {
    final words = fold(search);
    final kept = <(int, T)>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      if (words.isNotEmpty && !fold(searchText(r)).contains(words)) continue;
      if (filters.entries.any((f) {
        final c = columns[f.key];
        return c != null &&
            !f.value.test(value(r, f.key), c.kind, scale: c.scale);
      })) {
        continue;
      }
      kept.add((i, r));
    }
    if (sorts.isNotEmpty) {
      kept.sort((x, y) {
        for (final s in sorts) {
          for (final k in columns[s.key]?.sortBy ?? [s.key]) {
            final c = compareCells(value(x.$2, k), value(y.$2, k));
            if (c != 0) return s.desc ? -c : c;
          }
        }
        return x.$1.compareTo(y.$1);
      });
    }
    return [for (final k in kept) k.$2];
  }

  /// [sql] (no LIMIT) narrowed and ordered over every record it returns.
  (String, List<Object?>) wrap(
    String sql,
    List<Object?> args,
    Map<String, GridColumn> columns, {
    String? tie,
  }) {
    if (!active) return (sql, args);
    // named through the table: a column the query lacks is an error, not a
    // silent comparison with its own name
    String q(String key) => 'g."${key.replaceAll('"', '""')}"';
    // what the cell shows: 2026-7 for a number that restarts every year
    String shown(String key, GridColumn c) => switch (c.kind) {
      _ when c.sortBy.length > 1 => c.sortBy.map(q).join("||'-'||"),
      ColKind.status => sqlWords(q(key), const {
        'draft': 'مسودة',
        'posted': 'مرحّل',
        'cancelled': 'ملغى',
      }),
      ColKind.number => 'shown_num(${q(key)}*${c.scale})',
      _ => q(key),
    };
    final where = <String>[], more = <Object?>[];
    for (final f in filters.entries) {
      final c = columns[f.key];
      if (c == null) continue;
      final w = f.value.sql(
        c.sortBy.length > 1 ? '(${shown(f.key, c)})' : q(f.key),
        c.kind,
        scale: c.scale,
      );
      if (w == null) continue;
      where.add(w.$1);
      more.addAll(w.$2);
    }
    final words = fold(search);
    if (words.isNotEmpty && columns.isNotEmpty) {
      // amounts are matched with or without their thousands separators
      final digits = words.replaceAll(',', '');
      where.add(
        '(${columns.entries.map((e) => 'instr(fold(${shown(e.key, e.value)}),?)>0').join(' OR ')})',
      );
      more.addAll([
        for (final c in columns.values)
          c.kind == ColKind.number ? digits : words,
      ]);
    }
    final order = [
      for (final s in sorts)
        for (final k in columns[s.key]?.sortBy ?? [s.key])
          '${q(k)}${s.desc ? ' DESC' : ''}',
    ];
    // equal rows keep one order, so a page never repeats a record
    if (order.isNotEmpty && tie != null) order.add(q(tie));
    return (
      'SELECT * FROM ($sql) AS g'
          '${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}'
          '${order.isEmpty ? '' : ' ORDER BY ${order.join(', ')}'}',
      [...args, ...more],
    );
  }
}
