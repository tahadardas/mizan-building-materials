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
  });
  final Future<List<DRow>> Function(String sql, List<Object?> args) query;
  final String sql;
  final List<Object?> args;

  /// Change it to reload the current page (after an edit).
  final Object? stamp;
  final int pageSize;
  final Widget Function(BuildContext, List<DRow>) builder;

  @override
  State<PagedBox> createState() => _PagedBoxState();
}

class _PagedBoxState extends State<PagedBox> {
  int page = 0;
  bool more = false;
  late Future<List<DRow>> f = _load();

  Future<List<DRow>> _load() async {
    final n = widget.pageSize;
    // one extra row tells whether a next page exists
    final rows = await widget.query(
      '${widget.sql} LIMIT ${n + 1} OFFSET ${page * n}',
      widget.args,
    );
    final hasMore = rows.length > n;
    if (mounted && hasMore != more) setState(() => more = hasMore);
    return hasMore ? rows.sublist(0, n) : rows;
  }

  @override
  void didUpdateWidget(PagedBox old) {
    super.didUpdateWidget(old);
    final newQuery =
        old.sql != widget.sql || old.args.join('|') != widget.args.join('|');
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
            const SingleActivator(
              LogicalKeyboardKey.pageDown,
              control: true,
            ): () {
              if (more) _go(page + 1);
            },
            const SingleActivator(
              LogicalKeyboardKey.pageUp,
              control: true,
            ): () {
              if (page > 0) _go(page - 1);
            },
          },
          child: AsyncBox<List<DRow>>(future: f, builder: widget.builder),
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
            Text('صفحة ${page + 1}', style: const TextStyle(color: C.muted)),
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
