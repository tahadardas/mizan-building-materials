// The settings tab: ready templates, the saved ones and what can be done to them.
import '../../app/actions.dart';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/printing/template.dart';
import '../../core/printing/template_builtins.dart';
import '../../core/printing/template_store.dart';
import '../../app/providers.dart';
import '../../core/widgets/common.dart';
import 'designer_screen.dart';

class PrintTemplatesPage extends ConsumerStatefulWidget {
  const PrintTemplatesPage({super.key});

  @override
  ConsumerState<PrintTemplatesPage> createState() => _State();
}

class _State extends ConsumerState<PrintTemplatesPage> {
  List<SavedTemplate>? saved;
  TemplateStore get store => ref.read(servicesProvider).templates;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await store.list();
    if (mounted) setState(() => saved = r);
  }

  Future<void> _design(
    Template t, {
    int? id,
    String name = '',
    String kind = anyKind,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog.fullscreen(
        child: Designer(
          store: store,
          template: t,
          id: id,
          name: name,
          kind: kind,
        ),
      ),
    );
    await _load();
  }

  Future<void> _act(Future<void> Function() fn, [String? ok]) async {
    await guard(context, fn, ok: ok);
    await _load();
  }

  Future<void> _rename(SavedTemplate s) async {
    final r = await askTemplateName(context, s.name, s.kind);
    if (r == null || !mounted) return;
    await _act(
      () => store.save(
        id: s.id,
        name: r.$1,
        kind: r.$2,
        template: Template.decode(s.json),
      ),
      'حُفظ',
    );
  }

  Future<void> _export(SavedTemplate s) => _act(() async {
    final bytes = utf8.encode(await store.exportFile(s));
    final uri = await FilePicker.saveFile(
      dialogTitle: 'تصدير القالب',
      fileName: '${s.name.replaceAll(RegExp(r'[\\<>:"/|?*]'), '-')}.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
      bytes: bytes,
    );
    if (uri == null) return;
    final f = File.fromUri(uri);
    if (!await f.exists() || await f.length() == 0) await f.writeAsBytes(bytes);
  });

  Future<void> _import() => _act(() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    final f = picked.firstOrNull;
    if (f == null) return;
    await store.importFile(utf8.decode(await f.readAsBytes()));
  });

  Future<void> _versions(SavedTemplate s) async {
    final all = await store.versions(s.id);
    if (!mounted) return;
    final json = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('النسخ السابقة: ${s.name}'),
        children: [
          if (all.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('لا توجد نسخ سابقة بعد.'),
            ),
          for (final v in all)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, v['json'] as String),
              child: Text(
                'استعادة نسخة ${(v['saved_at'] as String).replaceFirst('T', ' ').substring(0, 19)}',
              ),
            ),
        ],
      ),
    );
    if (json == null || !mounted) return;
    await _act(
      () => store.save(
        id: s.id,
        name: s.name,
        kind: s.kind,
        template: Template.decode(json),
      ),
      'استُعيدت النسخة',
    );
  }

  @override
  Widget build(BuildContext context) {
    final edit = ref.watch(sessionProvider)!.can('settings:edit');
    final list = saved;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text(
          'قوالب جاهزة: اختر واحداً لتنسخه وتعدّله. يبقى الأصل كما هو.',
          style: TextStyle(color: C.muted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final b in builtinTemplates)
              ActionChip(
                avatar: const Icon(Icons.description_outlined, size: 18),
                label: Text(b.name),
                onPressed: edit
                    ? () => _design(b.build(), name: b.name, kind: b.kind)
                    : null,
              ),
            ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: const Text('صفحة فارغة'),
              onPressed: edit ? () => _design(Template()) : null,
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Expanded(
              child: Text(
                'قوالبي',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            if (edit)
              TextButton.icon(style: Act.add.quiet, 
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('استيراد قالب'),
                onPressed: _import,
              ),
          ],
        ),
        if (list == null)
          const Center(child: CircularProgressIndicator())
        else if (list.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text(
              'لم تحفظ قالباً بعد. المستندات تُطبع بالتنسيق المدمج.',
              textAlign: TextAlign.center,
            ),
          )
        else
          for (final s in list)
            Card(
              child: ListTile(
                title: Text(s.name),
                subtitle: Text(
                  '${templateKinds[s.kind] ?? s.kind}${s.isDefault ? ' — الافتراضي' : ''}',
                ),
                onTap: edit
                    ? () => _design(
                        Template.decode(s.json),
                        id: s.id,
                        name: s.name,
                        kind: s.kind,
                      )
                    : null,
                leading: IconButton(
                  tooltip: s.isDefault ? 'إلغاء الافتراضي' : 'اجعله الافتراضي',
                  icon: Icon(
                    s.isDefault ? Icons.star : Icons.star_border,
                    color: s.isDefault ? C.accent : C.muted,
                  ),
                  onPressed: edit
                      ? () =>
                            _act(() => store.setDefault(s.id, on: !s.isDefault))
                      : null,
                ),
                trailing: edit
                    ? PopupMenuButton<String>(
                        tooltip: 'إجراءات القالب',
                        onSelected: (v) async {
                          switch (v) {
                            case 'name':
                              await _rename(s);
                            case 'copy':
                              await _design(
                                Template.decode(s.json),
                                name: '${s.name} (نسخة)',
                                kind: s.kind,
                              );
                            case 'export':
                              await _export(s);
                            case 'old':
                              await _versions(s);
                            case 'delete':
                              if (await confirm(
                                context,
                                'حذف القالب «${s.name}» ونسخه السابقة؟',
                                yes: 'حذف',
                              )) {
                                await _act(() => store.delete(s.id), 'حُذف');
                              }
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'name',
                            child: Text('إعادة تسمية'),
                          ),
                          PopupMenuItem(value: 'copy', child: Text('نسخ')),
                          PopupMenuItem(value: 'export', child: Text('تصدير')),
                          PopupMenuItem(
                            value: 'old',
                            child: Text('النسخ السابقة'),
                          ),
                          PopupMenuItem(
 value: 'delete',
 child: Text('حذف', style: TextStyle(color: Color(0xFFDC2626))),
 ),
                        ],
                      )
                    : null,
              ),
            ),
      ],
    );
  }
}
