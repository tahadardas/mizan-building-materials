import 'package:flutter/material.dart';
import '../printing/export_service.dart';
import 'common.dart';
import 'fields.dart';

class ExportBar extends StatelessWidget {
  const ExportBar({super.key, required this.doc});
  final TableDoc? Function() doc;

  Future<void> _run(
    BuildContext c,
    Future<String?> Function(TableDoc d) f,
  ) async {
    final d = doc();
    if (d == null) {
      toast(c, 'لا توجد بيانات للتصدير', error: true);
      return;
    }
    await guard(c, () async {
      final p = await f(d);
      if (p != null && c.mounted) toast(c, 'تم الحفظ: $p');
    });
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      OutlinedButton.icon(
        onPressed: () => _run(context, (d) async {
          await ExportService.print(d);
          return null;
        }),
        icon: const Icon(Icons.print, size: 18),
        label: const Text('طباعة'),
      ),
      gap(6),
      OutlinedButton.icon(
        onPressed: () =>
            _run(context, (d) => ExportService.savePdf(d, d.title)),
        icon: const Icon(Icons.picture_as_pdf, size: 18),
        label: const Text('PDF'),
      ),
      gap(6),
      OutlinedButton.icon(
        onPressed: () =>
            _run(context, (d) => ExportService.saveXlsx(d, d.title)),
        icon: const Icon(Icons.table_chart, size: 18),
        label: const Text('Excel'),
      ),
    ],
  );
}
