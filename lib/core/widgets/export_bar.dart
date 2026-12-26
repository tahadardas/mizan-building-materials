import 'print_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../permissions/permissions.dart';
import '../printing/export_service.dart';
import 'busy.dart';
import 'common.dart';

class ExportBar extends ConsumerWidget {
  const ExportBar({super.key, required this.doc});
  final TableDoc? Function() doc;

  Future<void> _run(
    BuildContext c,
    Future<String?> Function(TableDoc d) f,
    String perm,
    Session? s,
  ) async {
    try {
      s.need(perm);
    } on PermissionDenied catch (e) {
      toast(c, e.toString(), error: true);
      return;
    }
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
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    final canPrint = s.allows('reports:print'),
        canExport = s.allows('reports:export');
    if (!canPrint && !canExport) return const SizedBox.shrink();
    // the buttons wrap when the window is narrow or enlarged
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (canPrint)
          IconButton(
            tooltip: 'معاينة وإعدادات الطباعة',
            icon: const Icon(Icons.preview_outlined),
            onPressed: () => _run(
              context,
              (d) async {
                await showPrintPreview(context, d);
                return null;
              },
              'reports:print',
              s,
            ),
          ),
        if (canPrint)
          BusyButton(
            kind: BusyKind.outlined,
            onPressed: () => _run(
              context,
              (d) async {
                await ExportService.print(d);
                return null;
              },
              'reports:print',
              s,
            ),
            icon: Icons.print,
            label: 'طباعة',
          ),
        if (canExport)
          BusyButton(
            kind: BusyKind.outlined,
            onPressed: () => _run(
              context,
              (d) => ExportService.savePdf(d, d.title),
              'reports:export',
              s,
            ),
            icon: Icons.picture_as_pdf,
            label: 'PDF',
          ),
        if (canExport)
          BusyButton(
            kind: BusyKind.outlined,
            onPressed: () => _run(
              context,
              (d) => ExportService.saveXlsx(d, d.title),
              'reports:export',
              s,
            ),
            icon: Icons.table_chart,
            label: 'Excel',
          ),
      ],
    );
  }
}
