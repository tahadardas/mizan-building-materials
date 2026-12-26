// The pages as they will print, beside the choices that shape them.
import '../../app/actions.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import '../../app/theme.dart';
import '../printing/export_service.dart';
import '../printing/print_settings.dart';
import 'commands.dart';
import 'common.dart';
import 'fields.dart';

Future<void> showPrintPreview(BuildContext context, TableDoc doc) =>
    showDialog<void>(context: context, builder: (_) => PrintPreview(doc));

class PrintPreview extends StatefulWidget {
  const PrintPreview(this.doc, {super.key});
  final TableDoc doc;

  @override
  State<PrintPreview> createState() => _PrintPreviewState();
}

class _PrintPreviewState extends State<PrintPreview> {
  PrintSettings settings = PrintSettings();
  List<Printer> printers = [];
  List<Uint8List> pages = [];
  final pagesText = TextEditingController();
  final _scroll = ScrollController();
  String? error;
  bool busy = true;
  double zoom = 1;
  int page = 0;
  int _ask = 0;

  String get kind => printKind(widget.doc);

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    settings = await ExportService.settingsFor(widget.doc);
    try {
      printers = await ExportService.printers();
    } catch (_) {
      // no print system: the preview and the files still work
    }
    await _draw();
  }

  @override
  void dispose() {
    pagesText.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _draw() async {
    final mine = ++_ask;
    if (!mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = await ExportService.pdf(widget.doc, settings);
      final drawn = <Uint8List>[];
      await for (final p in Printing.raster(bytes, dpi: 110)) {
        drawn.add(await p.toPng());
        if (mine != _ask) return;
      }
      if (!mounted || mine != _ask) return;
      pages = drawn;
      page = 0;
    } catch (e) {
      if (mine != _ask) return;
      error = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  /// Keeps the choice for this kind of document and redraws.
  void _set(VoidCallback change, {bool redraw = true}) {
    setState(change);
    ExportService.remember(widget.doc, settings);
    if (redraw) _draw();
  }

  Future<void> _run(Future<bool> Function() f) async {
    settings.pages = pagesText.text;
    await guard(context, () async {
      await f();
    });
  }

  Future<void> _print() async {
    final chosen = printers
        .where((p) => p.name == settings.printer)
        .firstOrNull;
    await _run(() async {
      // with no printer chosen the system dialog asks
      final result = chosen == null
          ? await ExportService.print(widget.doc, settings)
          : await ExportService.printDirect(widget.doc, settings, chosen);
      if (mounted) announcePrint(context, result);
      return result.ok;
    });
  }

  Widget _choices() {
    final custom = settings.paper == Paper.custom;
    return ListView(
      children: [
        DD(
          label: 'الطابعة',
          options: [
            const Opt('', 'حوار ويندوز'),
            for (final p in printers) Opt(p.name, p.name),
          ],
          value: printers.any((p) => p.name == settings.printer)
              ? settings.printer!
              : '',
          onChanged: (v) => _set(
            () => settings.printer = v == '' ? null : v as String,
            redraw: false,
          ),
        ),
        gap(),
        DD(
          label: 'الورق',
          options: [for (final p in Paper.values) Opt(p, p.label)],
          value: settings.paper,
          onChanged: (v) => _set(() => settings.paper = v as Paper),
        ),
        if (custom) ...[
          gap(),
          Row(
            children: [
              Expanded(
                child: _number(
                  'العرض (مم)',
                  settings.widthMm,
                  (v) => settings.widthMm = v.clamp(40, 500),
                ),
              ),
              gap(),
              Expanded(
                child: _number(
                  'الطول (مم)',
                  settings.heightMm,
                  (v) => settings.heightMm = v.clamp(60, 1000),
                ),
              ),
            ],
          ),
        ],
        if (!settings.paper.roll) ...[
          gap(),
          DD(
            label: 'الاتجاه',
            options: const [
              Opt('auto', 'حسب المستند'),
              Opt('portrait', 'طولي'),
              Opt('landscape', 'عرضي'),
            ],
            value: switch (settings.landscape) {
              null => 'auto',
              true => 'landscape',
              false => 'portrait',
            },
            onChanged: (v) => _set(
              () => settings.landscape = v == 'auto' ? null : v == 'landscape',
            ),
          ),
          gap(),
          _number(
            'الهامش (مم)',
            settings.marginMm,
            (v) => settings.marginMm = v.clamp(0, 40),
          ),
        ],
        gap(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('أبيض وأسود'),
          value: settings.grayscale,
          onChanged: (v) => _set(() => settings.grayscale = v),
        ),
        if (printers.any((p) => p.name == settings.printer)) ...[
          DD(
            label: 'النسخ',
            options: [for (var i = 1; i <= 5; i++) Opt(i, '$i')],
            value: settings.copies.clamp(1, 5),
            onChanged: (v) =>
                _set(() => settings.copies = v as int, redraw: false),
          ),
          gap(),
          TF(pagesText, 'الصفحات (فارغ: الكل، مثل 1-3)'),
        ] else
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'الطابعة والنسخ والصفحات تُختار من حوار ويندوز.',
              style: TextStyle(color: C.muted, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _number(String label, double value, ValueChanged<double> set) =>
      TextFormField(
        key: ValueKey('$label-$value'),
        initialValue: value == value.roundToDouble()
            ? '${value.round()}'
            : '$value',
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(labelText: label),
        onFieldSubmitted: (s) {
          final v = double.tryParse(s);
          if (v != null) _set(() => set(v));
        },
      );

  Widget _pages() {
    if (error != null) {
      return Center(
        child: Text(
          'تعذر رسم المعاينة: $error\nما زال بإمكانك الطباعة أو الحفظ PDF.',
          textAlign: TextAlign.center,
        ),
      );
    }
    if (busy || pages.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: 'الصفحة السابقة',
              icon: const Icon(Icons.navigate_before),
              onPressed: page > 0 ? () => setState(() => page--) : null,
            ),
            Text('صفحة ${page + 1} من ${pages.length}'),
            IconButton(
              tooltip: 'الصفحة التالية',
              icon: const Icon(Icons.navigate_next),
              onPressed: page < pages.length - 1
                  ? () => setState(() => page++)
                  : null,
            ),
            gap(24),
            IconButton(
              tooltip: 'تصغير',
              icon: const Icon(Icons.zoom_out),
              onPressed: () => setState(() => zoom = (zoom - .25).clamp(.5, 3)),
            ),
            Text('${(zoom * 100).round()}%'),
            IconButton(
              tooltip: 'تكبير',
              icon: const Icon(Icons.zoom_in),
              onPressed: () => setState(() => zoom = (zoom + .25).clamp(.5, 3)),
            ),
            TextButton(
              onPressed: () => setState(() => zoom = 1),
              child: const Text('ملاءمة العرض'),
            ),
          ],
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) => Scrollbar(
              controller: _scroll,
              child: SingleChildScrollView(
                controller: _scroll,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: box.maxWidth),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Material(
                          elevation: 3,
                          child: Image.memory(
                            pages[page],
                            width: (box.maxWidth - 24) * zoom,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => KeyScope(
    bindings: {
      once(LogicalKeyboardKey.escape): () => Navigator.pop(context),
      once(LogicalKeyboardKey.keyP, control: true): _print,
    },
    child: Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200, maxHeight: 900),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                bidi('معاينة الطباعة: ${widget.doc.title}'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: C.primary,
                ),
              ),
              gap(),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: 250, child: _choices()),
                    gap(12),
                    Expanded(
                      child: ColoredBox(color: C.bg, child: _pages()),
                    ),
                  ],
                ),
              ),
              gap(),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(style: Act.print.filled, 
                    autofocus: true,
                    onPressed: _print,
                    icon: const Icon(Icons.print),
                    label: const Text('طباعة (Ctrl+P)'),
                  ),
                  OutlinedButton.icon(style: Act.print.quiet, 
                    onPressed: () => _run(() async {
                      final p = await ExportService.savePdf(
                        widget.doc,
                        widget.doc.title,
                      );
                      if (p != null && context.mounted) {
                        toast(context, 'تم الحفظ: $p');
                      }
                      return true;
                    }),
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('حفظ PDF'),
                  ),
                  OutlinedButton(style: Act.close.quiet, 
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
