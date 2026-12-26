import '../../app/actions.dart';
import 'print_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../permissions/permissions.dart';
import '../printing/export_service.dart';
import 'busy.dart';
import 'common.dart';

class ExportBar extends ConsumerWidget {
  const ExportBar({super.key, required this.doc, this.official});
  final TableDoc? Function() doc;

  /// The signed document as built, offered when the view was reshaped.
  final TableDoc? Function()? official;

  Future<void> _run(
    BuildContext c,
    Future<String?> Function(TableDoc d) f,
    String perm,
    Session? s, {
    bool paper = true,
  }) async {
    try {
      s.need(perm);
    } on PermissionDenied catch (e) {
      toast(c, e.toString(), error: true);
      return;
    }
    var d = doc();
    if (d == null) {
      toast(c, 'لا توجد بيانات للتصدير', error: true);
      return;
    }
    final full = official?.call();
    if (paper && full?.seal != null && d.seal == null) {
      final signed = await showDialog<bool>(
        context: c,
        builder: (x) => AlertDialog(
          title: const Text('العرض الحالي مصفّى أو معاد ترتيبه'),
          content: const Text(
            'الكشف الرسمي يطبع كامل الحركة بترتيبها ويحمل رمز التحقق.\nالنسخة المخصّصة تطبع ما تراه وتوسم «غير موثّقة».',
          ),
          actions: [
            TextButton(
              style: Act.close.quiet,
              onPressed: () => Navigator.pop(x),
              child: const Text('رجوع'),
            ),
            OutlinedButton(
              style: Act.print.quiet,
              onPressed: () => Navigator.pop(x, false),
              child: const Text('نسخة مخصّصة'),
            ),
            FilledButton(
              autofocus: true,
              style: Act.print.filled,
              onPressed: () => Navigator.pop(x, true),
              child: const Text('الكشف الرسمي الموثّق'),
            ),
          ],
        ),
      );
      if (signed == null || !c.mounted) return;
      if (signed) d = full!;
    }
    final chosen = d;
    await guard(c, () async {
      final p = await f(chosen);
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
          IconButton(color: Act.print.ink, 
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
          BusyButton(act: Act.print, 
            kind: BusyKind.outlined,
            onPressed: () => _run(
              context,
              (d) async {
                final r = await ExportService.print(d);
                if (context.mounted) announcePrint(context, r);
                return null;
              },
              'reports:print',
              s,
            ),
            icon: Icons.print,
            label: 'طباعة',
          ),
        if (canExport)
          BusyButton(act: Act.print, 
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
              paper: false,
            ),
            icon: Icons.table_chart,
            label: 'Excel',
          ),
      ],
    );
  }
}
