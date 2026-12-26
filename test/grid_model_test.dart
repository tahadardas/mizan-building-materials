// Sorting and filtering mean the same in memory and in the database.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/widgets/grid_model.dart';

const rows = [
  {'name': 'أحمد الإبراهيم', 'no': 10, 'amount': 1000000, 'date': '2026-01-05'},
  {'name': 'احمد', 'no': 2, 'amount': 20000, 'date': '2026-02-01'},
  {'name': 'سَالم', 'no': 100, 'amount': -50000, 'date': '2026-02-01'},
  {'name': null, 'no': 1, 'amount': 0, 'date': '2025-12-31'},
];

const columns = <String, GridColumn>{
  'name': (kind: ColKind.text, scale: 1, sortBy: ['name']),
  'no': (kind: ColKind.number, scale: 10000, sortBy: ['no']),
  'amount': (kind: ColKind.number, scale: 1, sortBy: ['amount']),
  'date': (kind: ColKind.date, scale: 1, sortBy: ['date']),
};

void main() {
  test('numbers, dates and document numbers sort by value', () {
    expect((['10', '2', '100']..sort(compareCells)), ['2', '10', '100']);
    expect((['1,000', '-5', '999']..sort(compareCells)), ['-5', '999', '1,000']);
    expect((['2026-10', '2026-9']..sort(compareCells)), ['2026-9', '2026-10']);
    expect(fold('  إِبْرَاهِيمُ   ١٢ '), 'ابراهيم 12');
  });

  test('a screen search box finds other spellings', () async {
    final db = AppDatabase.memory();
    addTearDown(db.close);
    final r = await db.q(
      "SELECT has('أحمد إبراهيم', ?) a, has(NULL, ?) n, has(12, ?) d",
      ['%احمد ابراهيم%', '%%', '%1%'],
    );
    expect([r.first['a'], r.first['n'], r.first['d']], [1, 0, 1]);
  });

  test('the database gives the rows memory gives', () async {
    final db = AppDatabase.memory();
    addTearDown(db.close);
    final sql = [
      for (final r in rows)
        "SELECT ${r['name'] == null ? 'NULL' : "'${r['name']}'"} name,"
            " ${r['no']} no, ${r['amount']} amount, '${r['date']}' date",
    ].join(' UNION ALL ');
    final cases = <void Function(GridModel)>[
      (m) => m.filters['name'] = const ColFilter(Op.contains, a: 'احمد'),
      (m) => m.filters['name'] = const ColFilter(Op.empty),
      (m) => m.filters['amount'] = const ColFilter(Op.gt, a: '1'),
      (m) => m.filters['amount'] = const ColFilter(Op.negative),
      (m) => m.filters['no'] = const ColFilter(Op.between, a: '2', b: '10'),
      (m) => m.filters['date'] = const ColFilter(Op.between, a: '2026-01-01'),
      (m) => m.filters['name'] = const ColFilter(Op.anyOf, any: {'احمد'}),
      (m) => m.search = 'سالم',
      (m) => m
        ..cycleSort('date')
        ..cycleSort('date')
        ..cycleSort('no', add: true),
      (m) => m.cycleSort('amount'),
    ];
    for (final (i, set) in cases.indexed) {
      final m = GridModel();
      set(m);
      final memory = m.apply(
        rows,
        (r, k) => r[k],
        columns,
        (r) => r.values.whereType<Object>().join(' '),
      );
      final (q, args) = m.wrap(sql, const [], columns);
      final stored = await db.q(q, args);
      expect(
        [for (final r in stored) r['no']],
        [for (final r in memory) r['no']],
        reason: 'case $i',
      );
      expect(memory, isNotEmpty, reason: 'case $i');
    }
  });
}
