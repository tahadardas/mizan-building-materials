import 'commands.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../database/app_database.dart';
import 'fields.dart';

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
  });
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
  late Future<List<DRow>> f = _load();

  Future<List<DRow>> _load() async {
    final n = widget.pageSize, gen = ++_gen;
    final count = await widget.query(
      'SELECT COUNT(*) c FROM (${widget.sql})',
      widget.args,
    );
    final all = count.isEmpty ? 0 : count.first['c'] as int;
    // the last record of the last page was removed: show the page that exists
    var at = page;
    if (at > 0 && at * n >= all) at = all == 0 ? 0 : (all - 1) ~/ n;
    final rows = await widget.query(
      '${widget.sql} LIMIT $n OFFSET ${at * n}',
      widget.args,
    );
    // an older answer never overrides what a newer search shows
    if (mounted && gen == _gen) {
      setState(() {
        page = at;
        total = all;
        more = (at + 1) * n < all;
      });
    }
    return widget.upward ? rows.reversed.toList() : rows;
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
          child: AsyncBox<List<DRow>>(
            future: f,
            builder: widget.builder,
            onRetry: () => _go(page),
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
    ],
  );
}
