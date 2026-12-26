import '../../app/actions.dart';
import 'commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../printing/export_service.dart';
import 'busy.dart';
import 'common.dart';
import 'fields.dart';
import 'grid.dart';
import 'print_preview.dart';

/// Read-only document view with Print / PDF / Excel and custom actions.
Future<Object?> showDocPreview(
  BuildContext context,
  TableDoc doc, {
  List<Widget> actions = const [],
  Widget? navBar,
}) => showDialog<Object?>(
  context: context,
  builder: (_) => DocPreview(doc, actions: actions, navBar: navBar),
);

class DocPreview extends StatelessWidget {
  const DocPreview(this.doc, {super.key, this.actions = const [], this.navBar});
  final Widget? navBar;
  final TableDoc doc;
  final List<Widget> actions;

  Future<void> _export(BuildContext c, Future<String?> Function() f) async {
    final ok = await guard(c, () async {
      final p = await f();
      if (p != null && c.mounted) toast(c, 'تم الحفظ: $p');
    });
    if (!ok) return;
  }

  @override
  Widget build(BuildContext context) {
    final cols = [
      for (var i = 0; i < doc.headers.length; i++)
        Col(
          doc.headers[i],
          '$i',
          flex: i == 1 ? 3 : 1,
          type: doc.numeric.contains(i) ? CT.int_ : CT.text,
          fmt: (r) => '${r['$i'] ?? ''}',
        ),
    ];
    DRow toRow(List<String> l) => {
      for (var i = 0; i < l.length; i++) '$i': l[i],
    };
    return KeyScope(
      bindings: {
        once(LogicalKeyboardKey.escape): () => Navigator.pop(context),
        once(LogicalKeyboardKey.keyP, control: true): () =>
            _export(context, () async {
              final r = await ExportService.print(doc);
              if (context.mounted) announcePrint(context, r);
              return null;
            }),
      },
      child: Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980, maxHeight: 660),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (navBar != null) ...[navBar!, gap(6)],
                Text(
                  bidi(doc.title),
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: C.primary,
                  ),
                ),
                for (final l in doc.info)
                  Text(bidi(l), style: const TextStyle(color: C.muted)),
                gap(8),
                Expanded(
                  child: DataGrid(
                    copyModule: doc.module,
                    copyNeeds: doc.needs,
                    cols: cols,
                    rows: [for (final r in doc.rows) toRow(r)],
                    footer: doc.totals == null ? null : toRow(doc.totals!),
                  ),
                ),
                gap(8),
                for (final l in doc.footer)
                  Text(
                    bidi(l),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                gap(10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    BusyButton(
                      act: Act.print,
                      onPressed: () => _export(context, () async {
                        final r = await ExportService.print(doc);
                        if (context.mounted) announcePrint(context, r);
                        return null;
                      }),
                      icon: Icons.print,
                      label: 'طباعة (Ctrl+P)',
                    ),
                    OutlinedButton.icon(
                      style: Act.print.quiet,
                      onPressed: () => showPrintPreview(context, doc),
                      icon: const Icon(Icons.preview_outlined),
                      label: const Text('معاينة وإعدادات الطباعة'),
                    ),
                    BusyButton(
                      act: Act.print,
                      kind: BusyKind.outlined,
                      onPressed: () => _export(
                        context,
                        () => ExportService.savePdf(doc, doc.title),
                      ),
                      icon: Icons.picture_as_pdf,
                      label: 'PDF',
                    ),
                    BusyButton(
                      kind: BusyKind.outlined,
                      onPressed: () => _export(
                        context,
                        () => ExportService.saveXlsx(doc, doc.title),
                      ),
                      icon: Icons.table_chart,
                      label: 'Excel',
                    ),
                    ...actions,
                    OutlinedButton(
                      style: Act.close.quiet,
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إغلاق (Esc)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
