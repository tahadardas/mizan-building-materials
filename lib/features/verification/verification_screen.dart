// «التحقق من المستندات»: a scanner, a picture, the code or the number; what was
// signed beside the paper in hand.
import '../../app/actions.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/printing/export_service.dart';
import '../../core/printing/issue_service.dart';
import '../../core/printing/qr_image.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/print_preview.dart';
import 'signing_keys_menu.dart';

Future<void> showVerification(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) => const VerificationScreen(),
);

/// The colour and sign of each answer.
(Color, IconData) verifyLook(VerifyStatus s) => switch (s) {
  VerifyStatus.valid => (const Color(0xFF1B6E3C), Icons.verified),
  VerifyStatus.superseded => (const Color(0xFF8A6D00), Icons.history),
  VerifyStatus.cancelled => (const Color(0xFFB45309), Icons.cancel),
  VerifyStatus.badSignature ||
  VerifyStatus.mismatch => (const Color(0xFFB00020), Icons.gpp_bad),
  _ => (const Color(0xFF5F6B7A), Icons.help_outline),
};

class VerificationScreen extends ConsumerStatefulWidget {
  const VerificationScreen({super.key});

  @override
  ConsumerState<VerificationScreen> createState() => _State();
}

class _State extends ConsumerState<VerificationScreen> {
  final input = TextEditingController();
  final focus = FocusNode();
  Verification? result;

  /// Several documents under the typed number, waiting to be chosen from.
  List<Match> found = const [];
  bool busy = false;

  IssueService get issues => ref.read(servicesProvider).issues;

  @override
  void dispose() {
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  late final Future<bool> foreignKey = issues.keys.hasForeignKey();

  Future<void> _verify(String text) async {
    if (text.trim().isEmpty) return;
    await guard(context, () async {
      final all = await issues.matches(text);
      final r = all.length > 1 ? null : await issues.verify(text);
      if (mounted) {
        setState(() {
          result = r;
          found = all.length > 1 ? all : const [];
        });
      }
    });
    // the next paper can be scanned at once
    input.selection = TextSelection(
      baseOffset: 0,
      extentOffset: input.text.length,
    );
    focus.requestFocus();
  }

  Future<void> _paste() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    input.text = clip?.text?.trim() ?? '';
    await _verify(input.text);
  }

  Future<String?> _scan(String path, Uint8List bytes) async {
    if (!path.toLowerCase().endsWith('.pdf')) return readQr(bytes);
    var pages = 0;
    await for (final page in Printing.raster(bytes, dpi: 170)) {
      final code = await readQr(await page.toPng());
      if (code != null) return code;
      if (++pages == 10) break;
    }
    return null;
  }

  Future<void> _fromFile() async {
    await guard(context, () async {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['png', 'jpg', 'jpeg', 'pdf'],
      );
      final path = picked.firstOrNull?.path;
      if (path == null) return;
      setState(() => busy = true);
      final String? code;
      try {
        code = await _scan(path, await File(path).readAsBytes());
      } finally {
        if (mounted) setState(() => busy = false);
      }
      if (!mounted) return;
      if (code == null) {
        setState(() {
          found = const [];
          result = (
            status: VerifyStatus.unreadable,
            record: null,
            payload: null,
          );
        });
      } else {
        input.text = code;
        await _verify(code);
      }
    });
  }

  /// The signed values, to tick against the paper one by one.
  Future<void> _compare(TableDoc d) =>
      showDialog<void>(context: context, builder: (_) => _Compare(d));

  bool _may(String type) => ref
      .read(sessionProvider)!
      .can(
        type == 'statement'
            ? 'contacts:view'
            : type.startsWith('purchase')
            ? 'purchases:view'
            : 'sales:view',
      );

  static String _kind(String type) =>
      type == 'statement' ? 'كشف حساب' : typeLabel(type);

  Widget _choices() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'يوجد ${found.length} مستندات بهذا الرقم: اختر المطلوب',
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      for (final m in found)
        Card(
          child: ListTile(
            title: Text('${_kind(m.type)}  ${bidi(m.number)}'),
            subtitle: Text(
              !_may(m.type)
                  ? 'لا تملك صلاحية عرض تفاصيله'
                  : [
                      m.date,
                      if (m.party.isNotEmpty) m.party,
                      if (m.total != null)
                        '${fmtMoney(m.total!, m.cur)} ${m.cur}'
                      else
                        m.cur,
                      if (m.version != null) 'نسخة ${m.version}',
                      m.result.status.message,
                    ].join('  •  '),
            ),
            onTap: () => setState(() {
              result = m.result;
              found = const [];
            }),
          ),
        ),
    ],
  );

  /// The signed figures, to hold against the paper.
  String _details(Map<String, Object?> p) {
    final body = p['body'] as Map, cur = body['cur'] as String;
    String m(Object? v) => '${fmtMoney(v as int, cur)} $cur';
    final type = p['type'] as String;
    return [
      'النوع: ${_kind(type)}    الرقم: ${p['number']}    النسخة: ${p['version']}',
      if (type == 'statement') ...[
        'الحساب: ${body['party']}    من ${body['from']} إلى ${body['to']}',
        'الرصيد الختامي: ${body['closing']}    العملة: $cur',
      ] else ...[
        'الطرف: ${body['party']}    التاريخ: ${body['date']}',
        'الإجمالي: ${m(body['total'])}    المدفوع: ${m(body['paid'])}    المتبقي: ${m(body['remaining'])}',
      ],
    ].join('\n');
  }

  Widget _answer(Verification v) {
    final (color, icon) = verifyLook(v.status);
    final r = v.record, p = v.payload;
    final allowed = p != null && _may(p['type'] as String);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        border: Border.all(color: color, width: 2),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  v.status.message,
                  style: TextStyle(
                    color: color,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          if (r != null) ...[
            const SizedBox(height: 8),
            Text(
              'الرقم: ${r['number']}    النسخة: ${r['version']}    رمز التحقق: ${r['short_code']}\n'
              'صدر في: ${(r['issued_at'] as String).substring(0, 16).replaceFirst('T', ' ')}    '
              'مرات الطباعة: ${r['print_count']}'
              '${p == null ? '' : '\nالجهة: ${p['issuerName']}'}',
            ),
          ],
          if (allowed) ...[
            const SizedBox(height: 8),
            SelectableText(
              bidi(_details(p)),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.article_outlined),
                  label: const Text('عرض النسخة الأصلية'),
                  onPressed: () =>
                      showPrintPreview(context, issues.original(r!, p)),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.checklist),
                  label: const Text('مقارنة مع المستند الورقي'),
                  onPressed: () => _compare(issues.original(r!, p)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final edit = ref.watch(sessionProvider)!.can('settings:edit');
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'التحقق من المستندات',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ),
                if (edit) SigningKeysMenu(issues.keys),
                IconButton(color: Act.close.ink, 
                  tooltip: 'إغلاق',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: input,
              focusNode: focus,
              autofocus: true,
              decoration: const InputDecoration(
                labelText:
                    'امسح الرمز بالقارئ، أو اكتب رمز التحقق أو رقم المستند',
                prefixIcon: Icon(Icons.qr_code_scanner),
              ),
              onSubmitted: _verify,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: () => _verify(input.text),
                  child: const Text('تحقق'),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.paste),
                  label: const Text('لصق'),
                  onPressed: _paste,
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.image_search),
                  label: const Text('من صورة أو PDF'),
                  onPressed: busy ? null : _fromFile,
                ),
              ],
            ),
            const SizedBox(height: 16),
            FutureBuilder(
              future: foreignKey,
              builder: (_, f) => f.data != true
                  ? const SizedBox.shrink()
                  : const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'مفتاح توقيع سابق لا يُفتح على هذا الجهاز: ما وُقّع به يبقى قابلاً للتحقق، والمستندات الجديدة تُوقَّع بمفتاح جديد. لاستعادة السابق استخدم ملف الاسترداد من قائمة المفاتيح.',
                        style: TextStyle(color: C.danger),
                      ),
                    ),
            ),
            if (busy)
              const Center(child: CircularProgressIndicator())
            else if (found.isNotEmpty)
              _choices()
            else if (result != null)
              _answer(result!)
            else
              const Text(
                'لا حاجة إلى الإنترنت: التحقق من سجل هذا البرنامج ومفاتيحه.',
                style: TextStyle(color: C.muted),
              ),
          ],
        ),
      ),
    );
  }
}

class _Compare extends StatefulWidget {
  const _Compare(this.doc);
  final TableDoc doc;

  @override
  State<_Compare> createState() => _CompareState();
}

class _CompareState extends State<_Compare> {
  late final lines = [
    ...widget.doc.info,
    for (final r in widget.doc.rows)
      [
        for (var i = 0; i < r.length; i++)
          if (r[i].isNotEmpty) '${widget.doc.headers[i]}: ${r[i]}',
      ].join('  |  '),
    ...widget.doc.footer,
  ];
  final checked = <int>{};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('قارن مع الورقة (${checked.length} من ${lines.length})'),
    content: SizedBox(
      width: 640,
      height: 420,
      child: ListView.builder(
        itemCount: lines.length,
        itemBuilder: (_, i) => CheckboxListTile(
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(bidi(lines[i])),
          value: checked.contains(i),
          onChanged: (on) =>
              setState(() => on == true ? checked.add(i) : checked.remove(i)),
        ),
      ),
    ),
    actions: [
      TextButton(style: Act.close.quiet, 
        onPressed: () => Navigator.pop(context),
        child: const Text('إغلاق'),
      ),
    ],
  );
}
