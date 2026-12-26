// What a user chose for one table: columns and saved filters. Stored per user
// in the database through [GridStore].
import 'dart:convert';

import 'grid_model.dart';

class GridLayout {
  /// Column ids in the shown order; a column not listed comes after.
  List<String> order = [];
  Set<String> hidden = {};
  Map<String, double> widths = {};

  /// Leading columns that stay while the rest scroll sideways.
  int pinned = 0;
  bool numbers = false;

  /// Named filters and sortings, and the one applied on opening.
  Map<String, Map<String, Object?>> saved = {};
  String? opening;

  String encode() => jsonEncode({
    'order': order,
    'hidden': hidden.toList(),
    'widths': widths,
    'pinned': pinned,
    'numbers': numbers,
    'saved': saved,
    'opening': opening,
  });

  static GridLayout decode(String s) {
    final l = GridLayout();
    if (s.isEmpty) return l;
    try {
      final j = jsonDecode(s) as Map<String, Object?>;
      l.order = [for (final x in j['order'] as List) '$x'];
      l.hidden = {for (final x in j['hidden'] as List) '$x'};
      l.widths = {
        for (final e in (j['widths'] as Map).entries)
          '${e.key}': (e.value as num).toDouble(),
      };
      l.pinned = j['pinned'] as int;
      l.numbers = j['numbers'] == true;
      l.saved = {
        for (final e in (j['saved'] as Map).entries)
          '${e.key}': (e.value as Map).cast<String, Object?>(),
      };
      l.opening = j['opening'] as String?;
    } catch (_) {
      // a damaged setting is only a lost preference
      return GridLayout();
    }
    return l;
  }

  /// [ids] in the user's order, without the hidden ones.
  List<String> visible(List<String> ids) {
    final all = [
      ...order.where(ids.contains),
      ...ids.where((i) => !order.contains(i)),
    ];
    final shown = all.where((i) => !hidden.contains(i)).toList();
    return shown.isEmpty ? all : shown;
  }

  void move(List<String> ids, String from, String to) {
    final all = [
      ...order.where(ids.contains),
      ...ids.where((i) => !order.contains(i)),
    ];
    final at = all.indexOf(to);
    all
      ..remove(from)
      ..insert(at, from);
    order = all;
  }

  static Map<String, Object?> snapshot(GridModel m) => {
    'filters': {for (final f in m.filters.entries) f.key: f.value.toJson()},
    'sorts': [
      for (final s in m.sorts) [s.key, s.desc],
    ],
    'search': m.search,
  };

  static void restore(GridModel m, Map<String, Object?> s) {
    m.filters.clear();
    for (final e in (s['filters'] as Map? ?? const {}).entries) {
      final f = ColFilter.fromJson(e.value);
      if (f != null) m.filters['${e.key}'] = f;
    }
    m.sorts
      ..clear()
      ..addAll([
        for (final x in s['sorts'] as List? ?? const [])
          GridSort('${(x as List)[0]}', desc: x[1] == true),
      ]);
    m.search = '${s['search'] ?? ''}';
  }
}

/// Where layouts are kept; wired by Services.
class GridStore {
  static Future<String> Function(String table)? load;
  static Future<void> Function(String table, String value)? save;

  /// Sorting and filters as left, until sign-out.
  static final session = <String, GridModel>{};
}
