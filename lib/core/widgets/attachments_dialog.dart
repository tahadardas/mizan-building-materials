import '../../app/actions.dart';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../attachments.dart';
import 'common.dart';

/// The files kept with one document. [canChange] also guards adding/removing.
Future<void> showAttachments(
  BuildContext context, {
  required String kind,
  required String ref,
  required String title,
  required bool canChange,
}) async {
  final sv = ProviderScope.containerOf(context).read(servicesProvider);
  var rows = await sv.attachments.list(kind, ref);
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (c, set) {
        Future<void> reload() async {
          rows = await sv.attachments.list(kind, ref);
          if (c.mounted) set(() {});
        }

        return AlertDialog(
          title: Text('مرفقات $title'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (rows.isEmpty) const Text('لا مرفقات بعد'),
                  for (final r in rows)
                    ListTile(
                      leading: const Icon(Icons.attach_file),
                      title: Text('${r['name']}'),
                      subtitle: Text('${(r['size'] as int) ~/ 1024} ك.ب'),
                      onTap: () => guard(c, () async {
                        final path = await sv.attachments.export(
                          r['id'] as int,
                        );
                        await Process.run('explorer', [path]);
                      }),
                      trailing: !canChange
                          ? null
                          : IconButton(color: Act.delete.ink, 
                              tooltip: 'حذف المرفق',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () async {
                                if (!await confirm(c, 'حذف ${r['name']}؟')) {
                                  return;
                                }
                                await sv.attachments.remove(r['id'] as int);
                                await reload();
                              },
                            ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(style: Act.close.quiet, 
              onPressed: () => Navigator.pop(c),
              child: const Text('إغلاق'),
            ),
            if (canChange)
              FilledButton.icon(style: Act.add.filled, 
                icon: const Icon(Icons.add),
                label: const Text('إضافة صورة أو PDF'),
                onPressed: () => guard(c, () async {
                  final picked = await FilePicker.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: attachmentTypes,
                  );
                  final path = picked.firstOrNull?.path;
                  if (path == null) return;
                  await sv.attachments.add(
                    kind,
                    ref,
                    path,
                    await File(path).readAsBytes(),
                  );
                  await reload();
                }),
              ),
          ],
        );
      },
    ),
  );
}
