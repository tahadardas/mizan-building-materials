// «مصمم الفواتير والتقارير»: the designer itself. The list of templates is in
// templates_page.dart.
import '../../app/actions.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import '../../app/theme.dart';
import '../../core/printing/export_service.dart';
import '../../core/printing/template.dart';
import '../../core/printing/template_builtins.dart';
import '../../core/printing/template_store.dart';
import '../../core/widgets/common.dart';
import 'designer_model.dart';

part 'designer_canvas.dart';
part 'designer_panel.dart';

/// The documents a template can be tied to, by what their printed title says.
const templateKinds = <String, String>{
  anyKind: 'كل المستندات',
  'فاتورة مبيعات': 'فاتورة مبيعات',
  'فاتورة مشتريات': 'فاتورة مشتريات',
  'مرتجع مبيعات': 'مرتجع مبيعات',
  'مرتجع مشتريات': 'مرتجع مشتريات',
  'سند قبض': 'سند قبض',
  'سند دفع': 'سند دفع',
  'كشف حساب': 'كشف حساب',
  'إذن تسليم': 'إذن تسليم',
};

class Designer extends StatefulWidget {
  const Designer({
    super.key,
    required this.store,
    required this.template,
    required this.name,
    required this.kind,
    this.id,
  });

  final TemplateStore store;
  final Template template;
  final String name, kind;
  final int? id;

  @override
  State<Designer> createState() => _DesignerState();
}

class _DesignerState extends State<Designer> {
  late final m = DesignerModel(widget.template);
  late var name = widget.name;
  late var kind = widget.kind;
  late int? id = widget.id;
  late var _saved = widget.id == null ? '' : widget.template.encode();

  /// Screen pixels to a millimetre.
  double scale = 3;
  Map<int, Uint8List> pictures = {};
  final _keys = FocusNode(debugLabel: 'designer');
  final _scroll = ScrollController(), _across = ScrollController();
  Size? _size;
  Offset _dragged = Offset.zero;
  List<(TElement, double, double)> _from = const [];

  bool get dirty => m.template.encode() != _saved;

  @override
  void initState() {
    super.initState();
    _loadPictures();
  }

  @override
  void dispose() {
    _keys.dispose();
    _scroll.dispose();
    _across.dispose();
    super.dispose();
  }

  Future<void> _loadPictures() async {
    final p = await widget.store.assetsOf(m.template);
    if (mounted) setState(() => pictures = p);
  }

  void _update(VoidCallback change) => setState(change);

  void _pick(int i) {
    final keys = HardwareKeyboard.instance;
    setState(() {
      if (keys.isControlPressed || keys.isShiftPressed) {
        m.selected.contains(i) ? m.selected.remove(i) : m.selected.add(i);
      } else {
        m.selected
          ..clear()
          ..add(i);
      }
    });
    _keys.requestFocus();
  }

  void _dragStart(int i) {
    if (!m.selected.contains(i)) _pick(i);
    _keys.requestFocus();
    m.mark();
    _dragged = Offset.zero;
    _from = [for (final e in m.movable) (e, e.x, e.y)];
  }

  void _dragBy(Offset mm) => setState(() {
    _dragged += mm;
    final inner = m.template.width - 2 * m.template.margin;
    for (final (e, x, y) in _from) {
      e.x = m.snapped(x + _dragged.dx).clamp(0, math.max(0, inner - e.w));
      e.y = m.snapped(y + _dragged.dy).clamp(0, 250);
    }
  });

  void _dragEnd() => setState(() => _from = const []);

  void _add(ElementType type, [Band? band]) {
    setState(() {
      m.add(
        type,
        band ?? (m.chosen.isNotEmpty ? m.chosen.last.band : Band.body),
      );
    });
    _keys.requestFocus();
    if (type == ElementType.image) _chooseImage(m.chosen.single);
  }

  Future<void> _chooseImage(TElement e) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (_) => _Pictures(widget.store),
    );
    if (picked == null || !mounted) return;
    m.mark();
    e.asset = picked;
    await _loadPictures();
  }

  double get _fitWidth =>
      (MediaQuery.sizeOf(context).width - 520) / (m.template.width + 8);

  void _zoom(double to) => setState(() => scale = to.clamp(1.2, 8));

  Future<void> _preview() async {
    final json = m.template.encode();
    final assets = await widget.store.assetsOf(m.template);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _Preview(
        () => ExportService.pdf(sampleDoc(kind, rows: 45), null, (
          json: json,
          assets: assets,
        )),
      ),
    );
  }

  Future<void> _save({bool asNew = false}) async {
    var n = name;
    var k = kind;
    if (asNew || id == null || n.isEmpty) {
      final r = await askTemplateName(context, asNew ? '$n (نسخة)' : n, k);
      if (r == null) return;
      (n, k) = r;
    }
    if (!mounted) return;
    await guard(context, () async {
      final saved = await widget.store.save(
        id: asNew ? null : id,
        name: n,
        kind: k,
        template: m.template,
      );
      setState(() {
        id = saved;
        name = n;
        kind = k;
        _saved = m.template.encode();
      });
    }, ok: 'حُفظ القالب');
    // told at once, while the designer can still be put right
    final why = signedKinds.contains(k) ? officialProblem(m.template) : null;
    if (why != null && mounted) {
      toast(context, 'تنبيه: لا يصلح قالباً رسمياً لأنه $why', error: true);
    }
  }

  Future<void> _close() async {
    if (dirty &&
        !await confirm(
          context,
          'في القالب تعديلات لم تُحفظ. الخروج دون حفظ؟',
          yes: 'خروج دون حفظ',
        )) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  KeyEventResult _key(FocusNode _, KeyEvent k) {
    if (k is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed;
    final step = keys.isShiftPressed ? 5.0 : (m.snap > 0 ? m.snap : .5);
    final key = k.physicalKey;
    VoidCallback? act;
    if (ctrl) {
      // by position, so it works with the Arabic layout on
      act = switch (key) {
        PhysicalKeyboardKey.keyZ => m.undo,
        PhysicalKeyboardKey.keyY => m.redo,
        PhysicalKeyboardKey.keyC => m.copy,
        PhysicalKeyboardKey.keyV => m.paste,
        PhysicalKeyboardKey.keyD => m.duplicate,
        PhysicalKeyboardKey.keyA => m.selectAll,
        PhysicalKeyboardKey.keyS => _save,
        _ => null,
      };
    } else {
      Offset? by = switch (k.logicalKey) {
        LogicalKeyboardKey.arrowLeft => Offset(-step, 0),
        LogicalKeyboardKey.arrowRight => Offset(step, 0),
        LogicalKeyboardKey.arrowUp => Offset(0, -step),
        LogicalKeyboardKey.arrowDown => Offset(0, step),
        _ => null,
      };
      if (by != null) {
        act = () {
          m.mark();
          m.move(by.dx, by.dy);
        };
      } else if (k.logicalKey == LogicalKeyboardKey.delete) {
        act = m.delete;
      } else if (k.logicalKey == LogicalKeyboardKey.escape) {
        act = m.selected.isEmpty ? _close : m.selected.clear;
      }
    }
    if (act == null) return KeyEventResult.ignored;
    setState(act);
    return KeyEventResult.handled;
  }

  Widget _tool(IconData icon, String tip, VoidCallback? go) => IconButton(
    tooltip: tip,
    icon: Icon(icon, size: 20),
    onPressed: go == null ? null : () => setState(go),
  );

  Widget _toolbar() {
    final some = m.selected.isNotEmpty;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _tool(Icons.undo, 'تراجع (Ctrl+Z)', m.canUndo ? m.undo : null),
        _tool(Icons.redo, 'إعادة (Ctrl+Y)', m.canRedo ? m.redo : null),
        _tool(Icons.copy, 'نسخ (Ctrl+C)', some ? m.copy : null),
        _tool(Icons.paste, 'لصق (Ctrl+V)', m.paste),
        _tool(
          Icons.control_point_duplicate,
          'تكرار (Ctrl+D)',
          some ? m.duplicate : null,
        ),
        _tool(Icons.select_all, 'تحديد الكل (Ctrl+A)', m.selectAll),
        _tool(Icons.delete_outline, 'حذف (Delete)', some ? m.delete : null),
        const SizedBox(width: 12),
        for (final (icon, tip, edge) in const [
          (Icons.align_horizontal_left, 'محاذاة لليسار', Edge.left),
          (Icons.align_horizontal_center, 'توسيط أفقي', Edge.centre),
          (Icons.align_horizontal_right, 'محاذاة لليمين', Edge.right),
          (Icons.align_vertical_top, 'محاذاة للأعلى', Edge.top),
          (Icons.align_vertical_center, 'توسيط عمودي', Edge.middle),
          (Icons.align_vertical_bottom, 'محاذاة للأسفل', Edge.bottom),
        ])
          _tool(icon, tip, some ? () => m.align(edge) : null),
        _tool(
          Icons.horizontal_distribute,
          'توزيع أفقي',
          m.selected.length > 2 ? () => m.distribute(across: true) : null,
        ),
        _tool(
          Icons.vertical_distribute,
          'توزيع عمودي',
          m.selected.length > 2 ? () => m.distribute(across: false) : null,
        ),
        _tool(
          Icons.flip_to_front,
          'إلى الأمام',
          some ? () => m.raise(front: true) : null,
        ),
        _tool(
          Icons.flip_to_back,
          'إلى الخلف',
          some ? () => m.raise(front: false) : null,
        ),
        const SizedBox(width: 12),
        FilterChip(
          label: const Text('الالتصاق بالشبكة'),
          selected: m.snap > 0,
          onSelected: (on) => setState(() => m.snap = on ? 1 : 0),
        ),
        _tool(Icons.zoom_out, 'تصغير', () => _zoom(scale - .4)),
        Text('${(scale / 3 * 100).round()}%'),
        _tool(Icons.zoom_in, 'تكبير', () => _zoom(scale + .4)),
        _tool(Icons.fit_screen, 'ملاءمة العرض', () => _zoom(_fitWidth)),
      ],
    );
  }

  /// Elements to take: press to add, or drag onto a band.
  Widget _palette() => ListView(
    padding: const EdgeInsets.all(8),
    children: [
      for (final t in ElementType.values)
        Draggable<ElementType>(
          data: t,
          feedback: Material(
            elevation: 4,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(t.label),
            ),
          ),
          child: ListTile(
            dense: true,
            leading: Icon(_typeIcons[t], size: 20),
            title: Text(t.label),
            onTap: () => _add(t),
          ),
        ),
      const Divider(),
      PopupMenuButton<String>(
        tooltip: 'إضافة حقل من بيانات المستند',
        onSelected: (key) => setState(() {
          m.add(ElementType.text, Band.body);
          m.chosen.single.text = '{{$key}}';
        }),
        itemBuilder: (_) => [
          for (final f in fieldLabels.entries)
            PopupMenuItem(value: f.key, child: Text(f.value)),
        ],
        child: const ListTile(
          dense: true,
          leading: Icon(Icons.data_object, size: 20),
          title: Text('حقل متغير…'),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (done, _) {
      if (!done) _close();
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          '${name.isEmpty ? 'قالب جديد' : name} — ${templateKinds[kind] ?? kind}${dirty ? ' *' : ''}',
        ),
        leading: IconButton(color: Act.close.ink, 
          tooltip: 'إغلاق',
          icon: const Icon(Icons.close),
          onPressed: _close,
        ),
        actions: [
          TextButton.icon(style: Act.print.quiet, 
            icon: const Icon(Icons.visibility_outlined),
            label: const Text('معاينة'),
            onPressed: _preview,
          ),
          TextButton(
            onPressed: () => _save(asNew: true),
            child: const Text('حفظ باسم'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.save),
            label: const Text('حفظ (Ctrl+S)'),
            onPressed: _save,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          _toolbar(),
          const Divider(height: 1),
          Expanded(
            child: Row(
              children: [
                SizedBox(width: 170, child: _palette()),
                Expanded(
                  child: ColoredBox(
                    color: const Color(0xFFDDE1E7),
                    child: Focus(
                      focusNode: _keys,
                      autofocus: true,
                      onKeyEvent: _key,
                      child: Scrollbar(
                        controller: _scroll,
                        child: SingleChildScrollView(
                          controller: _scroll,
                          child: SingleChildScrollView(
                            controller: _across,
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.all(16),
                            child: _page(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 300, child: _panel()),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

const _typeIcons = {
  ElementType.text: Icons.text_fields,
  ElementType.image: Icons.image_outlined,
  ElementType.line: Icons.horizontal_rule,
  ElementType.rect: Icons.crop_square,
  ElementType.qr: Icons.qr_code_2,
  ElementType.barcode: Icons.view_week,
  ElementType.signature: Icons.draw_outlined,
  ElementType.watermark: Icons.branding_watermark_outlined,
};

/// Asks for a template's name and the documents it is for.
Future<(String, String)?> askTemplateName(
  BuildContext context,
  String name,
  String kind,
) async {
  final text = TextEditingController(text: name);
  var k = kind;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('اسم القالب'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: text,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'الاسم'),
              onSubmitted: (_) => Navigator.pop(c, true),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: templateKinds.containsKey(k) ? k : anyKind,
              decoration: const InputDecoration(labelText: 'يُستخدم لـ'),
              items: [
                for (final e in templateKinds.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) => k = v ?? k,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(style: Act.close.quiet, 
          onPressed: () => Navigator.pop(c, false),
          child: const Text('رجوع'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('موافق'),
        ),
      ],
    ),
  );
  final result = text.text.trim();
  return ok == true && result.isNotEmpty ? (result, k) : null;
}
