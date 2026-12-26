import 'commands.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../database/app_database.dart';
import 'fields.dart';
import 'grid.dart';

/// Pages a SELECT so that no old record is ever hidden behind a fixed LIMIT.
/// [sql] must have no LIMIT clause; search/filtering belongs inside it so it
/// covers ALL records, not only the shown page.
class PagedBox extends StatefulWidget {
  const PagedBox({
    super.key,
    required this.query,
    required this.sql,
    required this.builder,
    this.args = const [],
    this.stamp,
    this.pageSize = 200,
    this.upward = false,
    this.totals,
  });

  /// Figures shown under the pager, of every record that passes: [sql] is the
  /// list's own query as searched, filtered and ordered.
  final Future<Widget> Function(String sql, List<Object?> args)? totals;
  final Future<List<DRow>> Function(String sql, List<Object?> args) query;
  final String sql;
  final List<Object?> args;

  /// Change it to reload the current page (after an edit).
  final Object? stamp;
  final int pageSize;

  /// [sql] pages from the newest back; each page reads from oldest to newest.
  final bool upward;
  final Widget Function(BuildContext, List<DRow>) builder;

  @override
  State<PagedBox> createState() => _PagedBoxState();
}

class _PagedBoxState extends State<PagedBox> {
  int page = 0;
  bool more = false;
  int total = 0, _gen = 0;
  Future<Widget>? foot;
  late Future<List<DRow>> f = _load();

  /// Sorting and filters of the shown table, applied inside the query so they
  /// reach every record.
  late GridModel model = GridStore.session.putIfAbsent(
    'paged:${widget.sql}',
    GridModel.new,
  );
  Map<String, GridColumn> columns = const {};
  String? tie;

  (String, List<Object?>) get _asked =>
      model.wrap(widget.sql, widget.args, columns, tie: tie);

  Future<List<DRow>> _load() async {
    final n = widget.pageSize, gen = ++_gen;
    final (sql, args) = _asked;
    foot = widget.totals?.call(sql, args);
    final count = await widget.query('SELECT COUNT(*) c FROM ($sql)', args);
    final all = count.isEmpty ? 0 : count.first['c'] as int;
    // the last record of the last page was removed: show the page that exists
    var at = page;
    if (at > 0 && at * n >= all) at = all == 0 ? 0 : (all - 1) ~/ n;
    final rows = await widget.query('$sql LIMIT $n OFFSET ${at * n}', args);
    if (rows.isNotEmpty && rows.first.containsKey('id')) tie = 'id';
    // an older answer never overrides what a newer search shows
    if (mounted && gen == _gen) {
      setState(() {
        page = at;
        total = all;
        more = (at + 1) * n < all;
      });
    }
    // an order the user chose is read as chosen
    return widget.upward && model.sorts.isEmpty ? rows.reversed.toList() : rows;
  }

  @override
  void didUpdateWidget(PagedBox old) {
    super.didUpdateWidget(old);
    final newQuery =
        old.sql != widget.sql || !listEquals(old.args, widget.args);
    if (newQuery) page = 0;
    if (newQuery || old.stamp != widget.stamp) f = _load();
  }

  void _go(int p) => setState(() {
    page = p;
    f = _load();
  });

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        // Ctrl+PageDown / Ctrl+PageUp turn the page (plain PageUp/Down move
        // inside the grid)
        child: CallbackShortcuts(
          bindings: {
            once(LogicalKeyboardKey.pageDown, control: true): () {
              if (more) _go(page + 1);
            },
            once(LogicalKeyboardKey.pageUp, control: true): () {
              if (page > 0) _go(page - 1);
            },
          },
          child: GridHost(
            model: model,
            ready: columns.isNotEmpty,
            changed: (c) {
              columns = c;
              _go(0);
            },
            all: () {
              final (sql, args) = _asked;
              return widget.query(sql, args);
            },
            child: AsyncBox<List<DRow>>(
              future: f,
              builder: widget.builder,
              onRetry: () => _go(page),
            ),
          ),
        ),
      ),
      if (page > 0 || more)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextButton.icon(
              onPressed: page > 0 ? () => _go(page - 1) : null,
              icon: const Icon(Icons.navigate_before),
              label: const Text('الأحدث'),
            ),
            Text(
              'صفحة ${page + 1} من ${(total / widget.pageSize).ceil()}  •  $total نتيجة',
              style: const TextStyle(color: C.muted),
            ),
            TextButton.icon(
              onPressed: more ? () => _go(page + 1) : null,
              icon: const Icon(Icons.navigate_next),
              label: const Text('الأقدم'),
            ),
          ],
        ),
      if (widget.totals != null)
        FutureBuilder<Widget>(
          future: foot,
          builder: (_, snap) => snap.hasError
              ? Text(
                  'تعذر حساب الإجماليات: ${snap.error}',
                  style: const TextStyle(color: Colors.red),
                )
              : snap.data ?? const SizedBox.shrink(),
        ),
    ],
  );
}
