// The list of reports with its search and favourites, grouping of a plain
// report, and the printed copy of exactly what the table shows.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/grid_model.dart';
import 'report_defs.dart';

/// What a user keeps about the list, stored like a table layout.
class ReportPrefs {
  Set<String> favourites = {};
  List<String> recent = [];
  Set<String> closed = {};

  static const _key = 'reports:list';

  static Future<ReportPrefs> load() async {
    final p = ReportPrefs();
    final s = await GridStore.load?.call(_key) ?? '';
    if (s.isEmpty) return p;
    try {
      final j = jsonDecode(s) as Map<String, Object?>;
      p.favourites = {for (final x in j['fav'] as List) '$x'};
      p.recent = [for (final x in j['recent'] as List) '$x'];
      p.closed = {for (final x in j['closed'] as List) '$x'};
    } catch (_) {
      // a damaged setting is only a lost preference
    }
    return p;
  }

  void save() => GridStore.save?.call(
    _key,
    jsonEncode({
      'fav': favourites.toList(),
      'recent': recent,
      'closed': closed.toList(),
    }),
  );

  void opened(String id) {
    recent = [id, ...recent.where((x) => x != id)].take(5).toList();
    save();
  }
}

class ReportList extends StatefulWidget {
  const ReportList({
    super.key,
    required this.defs,
    required this.selected,
    required this.prefs,
    required this.onOpen,
  });
  final List<RDef> defs;
  final String? selected;
  final ReportPrefs prefs;
  final ValueChanged<RDef> onOpen;

  @override
  State<ReportList> createState() => _ReportListState();
}

class _ReportListState extends State<ReportList> {
  final find = TextEditingController();

  @override
  void dispose() {
    find.dispose();
    super.dispose();
  }

  Widget _item(RDef r) {
    final p = widget.prefs, star = p.favourites.contains(r.id);
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 10, end: 2),
      selected: widget.selected == r.id,
      selectedTileColor: C.secondary.withValues(alpha: .12),
      title: Text(r.title, style: const TextStyle(fontSize: 13)),
      trailing: IconButton(
        tooltip: star ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة',
        icon: Icon(
          star ? Icons.star : Icons.star_border,
          size: 16,
          color: star ? C.secondary : C.line,
        ),
        onPressed: () => setState(() {
          star ? p.favourites.remove(r.id) : p.favourites.add(r.id);
          p.save();
        }),
      ),
      onTap: () => widget.onOpen(r),
    );
  }

  List<Widget> _section(String name, List<RDef> items, {bool open = false}) {
    if (items.isEmpty) return const [];
    final shut = !open && widget.prefs.closed.contains(name);
    return [
      InkWell(
        onTap: () => setState(() {
          shut
              ? widget.prefs.closed.remove(name)
              : widget.prefs.closed.add(name);
          widget.prefs.save();
        }),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: C.primary,
                  ),
                ),
              ),
              Icon(
                shut ? Icons.expand_more : Icons.expand_less,
                size: 16,
                color: C.muted,
              ),
            ],
          ),
        ),
      ),
      if (!shut)
        for (final r in items) _item(r),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final words = fold(find.text);
    final found = [
      for (final d in widget.defs)
        if (fold('${d.title} ${d.group}').contains(words)) d,
    ];
    final byId = {for (final d in widget.defs) d.id: d};
    final groups = <String, List<RDef>>{};
    for (final d in found) {
      groups.putIfAbsent(d.group, () => []).add(d);
    }
    return Card(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
            child: TextField(
              controller: find,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'ابحث عن تقرير',
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(6),
              children: [
                if (words.isEmpty) ...[
                  ..._section('المفضلة', [
                    for (final d in widget.defs)
                      if (widget.prefs.favourites.contains(d.id)) d,
                  ]),
                  ..._section('المستخدمة مؤخراً', [
                    for (final id in widget.prefs.recent) ?byId[id],
                  ]),
                ],
                for (final g in groups.entries)
                  ..._section(g.key, g.value, open: words.isNotEmpty),
                if (found.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      'لا يوجد تقرير بهذا الاسم',
                      style: TextStyle(color: C.muted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Only a plain list can be grouped: lines with a running balance or their own
/// subtotals keep the order they were computed in.
bool canGroup(RData d) =>
    d.lead.isEmpty &&
    d.subtotals.isEmpty &&
    d.strong.isEmpty &&
    d.rows.length > 1;

final _noSum = RegExp(r'سعر|رصيد|متوسط|%|الحد|#|رقم|متوقع|متوفر');

/// The rows gathered by column [by], each group headed by its value and closed
/// by the sums of its amounts. A sum never mixes currencies or units.
RData grouped(RData d, int by) {
  final order = [for (var i = 0; i < d.rows.length; i++) i]
    ..sort((a, b) {
      final c = compareCells(d.rows[a][by], d.rows[b][by]);
      return c != 0 ? c : a.compareTo(b);
    });
  final currency = d.headers.indexOf('العملة'),
      unit = d.headers.indexOf('الوحدة');
  final rows = <List<String>>[];
  final refs = <String?>[];
  final strong = <int>{};
  void add(List<String> row, String? ref, {bool bold = false}) {
    if (bold) strong.add(rows.length);
    rows.add(row);
    refs.add(ref);
  }

  List<String> blank() => List.filled(d.headers.length, '');
  for (var at = 0; at < order.length;) {
    final value = d.rows[order[at]][by];
    var end = at;
    while (end < order.length && d.rows[order[end]][by] == value) {
      end++;
    }
    final group = order.sublist(at, end);
    add(
      blank()..[0] = '${d.headers[by]}: ${value.isEmpty ? '(فارغ)' : value}',
      null,
      bold: true,
    );
    for (final i in group) {
      add(d.rows[i], d.refs?[i]);
    }
    final sums = blank()..[0] = 'المجموع (${group.length})';
    for (final col in d.numeric) {
      if (col == 0 || col == by || _noSum.hasMatch(d.headers[col])) continue;
      final kinds = d.headers[col].contains('كمي') ? unit : currency;
      if (kinds >= 0 && {for (final i in group) d.rows[i][kinds]}.length > 1) {
        continue;
      }
      var total = 0;
      var readable = true;
      for (final i in group) {
        final cell = d.rows[i][col];
        final v = cell.isEmpty ? 0 : shownNumber(cell);
        if (v == null) {
          readable = false;
          break;
        }
        total += v;
      }
      if (readable) sums[col] = Fx.fmt(total, Fx.mScale, trim: true);
    }
    add(sums, null, bold: true);
    at = end;
  }
  return RData(
    d.headers,
    rows,
    numeric: d.numeric,
    totals: d.totals,
    note: d.note,
    refs: d.refs == null ? null : refs,
    strong: strong,
    noteInRows: d.noteInRows,
    footer: d.footer,
  );
}

/// [doc] as the table now shows it: the same columns, rows and order. A total
/// of everything is left off a filtered copy.
/// The mark on a copy of a signed document that was filtered or reordered.
const customCopy = 'نسخة مخصّصة غير موثّقة';

/// A report's cells are keyed by their place; another table says where each
/// column is ([index]) and how its rows read ([cells]).
TableDoc asShown(
  TableDoc doc,
  GridShown? view, {
  int Function(Col c)? index,
  List<String> Function(Map<String, Object?> r)? cells,
}) {
  if (view == null) return doc;
  final at = [for (final c in view.cols) index?.call(c) ?? int.parse(c.key)];
  List<String> read(Map<String, Object?> r) =>
      cells?.call(r) ??
      [for (var i = 0; i < doc.headers.length; i++) '${r['$i'] ?? ''}'];
  final rows = [
    for (final r in view.rows) [for (final i in at) read(r)[i]],
  ];
  final same =
      !view.filtering &&
      at.length == doc.headers.length &&
      [for (var i = 0; i < at.length; i++) at[i] == i].every((x) => x);
  // a signature covers the document as built: a re-shaped view is not it
  final official =
      same &&
      rows.length == doc.rows.length &&
      [
        for (var i = 0; i < rows.length; i++)
          rows[i].join('\u0000') == doc.rows[i].join('\u0000'),
      ].every((x) => x);
  return TableDoc(
    title: doc.title,
    subtitle: doc.subtitle,
    info: [
      ...doc.info,
      if (view.filtering) 'نسخة مصفّاة: ${rows.length} سطراً مطابقاً',
    ],
    headers: [for (final i in at) doc.headers[i]],
    rows: rows,
    footer: doc.footer,
    strong: {
      for (var i = 0; i < view.rows.length; i++)
        if (view.rows[i]['_strong'] == true) i,
    },
    totals: view.filtering || doc.totals == null
        ? null
        : (same ? doc.totals : [for (final i in at) doc.totals![i]]),
    numeric: {
      for (var j = 0; j < at.length; j++)
        if (doc.numeric.contains(at[j])) j,
    },
    landscape: at.length > 6,
    module: doc.module,
    needs: doc.needs,
    signatures: doc.signatures,
    fields: {
      ...doc.fields,
      if (doc.seal != null && !official) ...const {
        'document.code': customCopy,
        'document.mark': customCopy,
      },
    },
    seal: official ? doc.seal : null,
  );
}
