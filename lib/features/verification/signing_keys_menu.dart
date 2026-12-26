// Recovery file and rotation of the signing keys.
import '../../app/actions.dart';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/accounting/accounting_service.dart';
import '../../core/printing/signing_keys.dart';
import '../../core/widgets/common.dart';

class SigningKeysMenu extends StatelessWidget {
  const SigningKeysMenu(this.keys, {super.key});
  final SigningKeys keys;

  Future<String?> _password(BuildContext context, String title) {
    final text = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: text,
          autofocus: true,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'كلمة المرور'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(c),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, text.text),
            child: const Text('موافق'),
          ),
        ],
      ),
    );
  }

  Future<void> _export(BuildContext context) async {
    final word = await _password(
      context,
      'كلمة مرور ملف الاسترداد (8 أحرف على الأقل)',
    );
    if (word == null || !context.mounted) return;
    final again = await _password(context, 'أعد كتابة كلمة المرور');
    if (again == null || !context.mounted) return;
    await guard(context, () async {
      if (word != again) throw AppException('كلمتا المرور مختلفتان');
      final bytes = utf8.encode(await keys.export(word));
      final uri = await FilePicker.saveFile(
        dialogTitle: 'حفظ ملف استرداد التوقيع',
        fileName: 'mizan-signing-recovery.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (uri == null) return;
      final f = File.fromUri(uri);
      if (!await f.exists() || await f.length() == 0) {
        await f.writeAsBytes(bytes);
      }
      if (context.mounted) toast(context, 'حُفظ ملف الاسترداد');
    });
  }

  Future<void> _restore(BuildContext context) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    final path = picked.firstOrNull?.path;
    if (path == null || !context.mounted) return;
    final word = await _password(context, 'كلمة مرور ملف الاسترداد');
    if (word == null || !context.mounted) return;
    await guard(
      context,
      () async => keys.restore(await File(path).readAsString(), word),
      ok: 'استُعيدت مفاتيح التوقيع',
    );
  }

  Future<void> _rotate(BuildContext context) async {
    if (!await confirm(
      context,
      'إنشاء مفتاح توقيع جديد؟ المستندات القديمة تبقى قابلة للتحقق.',
      yes: 'إنشاء',
    )) {
      return;
    }
    if (!context.mounted) return;
    await guard(context, keys.rotate, ok: 'أُنشئ مفتاح جديد');
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<int>(
    tooltip: 'مفاتيح التوقيع',
    icon: const Icon(Icons.key),
    onSelected: (v) => switch (v) {
      0 => _export(context),
      1 => _restore(context),
      _ => _rotate(context),
    },
    itemBuilder: (_) => const [
      PopupMenuItem(value: 0, child: Text('حفظ ملف استرداد المفاتيح')),
      PopupMenuItem(value: 1, child: Text('استعادة المفاتيح من ملف')),
      PopupMenuItem(value: 2, child: Text('مفتاح توقيع جديد')),
    ],
  );
}
