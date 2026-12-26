part of 'designer_screen.dart';

/// The side panel: the chosen element's properties, else the page and table.
extension _Panel on _DesignerState {
  Widget _panel() {
    final one = m.selected.length == 1 ? m.chosen.single : null;
    return ListView(
      // another element gets fresh boxes: a half-typed one never carries over
      key: ValueKey(one == null ? 'page' : identityHashCode(one)),
      padding: const EdgeInsets.all(12),
      children: one != null
          ? _elementProps(one)
          : (m.selected.isEmpty
                ? _pageProps()
                : [Text('${m.selected.length} عناصر محددة')]),
    );
  }

  void _set(VoidCallback change) {
    m.mark();
    _update(change);
  }

  Widget _number(String label, double value, ValueChanged<double> set) =>
      _Num(label, value, (v) => _set(() => set(v)));

  Widget _pair(Widget a, Widget b) => Row(
    children: [
      Expanded(child: a),
      const SizedBox(width: 8),
      Expanded(child: b),
    ],
  );

  Widget _check(String label, bool value, ValueChanged<bool> set) =>
      CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: value,
        onChanged: (v) => _set(() => set(v ?? false)),
      );

  Widget _colors(String label, int? value, ValueChanged<int?> set, bool none) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('$label: '),
            for (final c in [
              if (none) null,
              0x000000,
              0x555555,
              0xFFFFFF,
              0x1F3A5F,
              0xF2B705,
              0xB00020,
              0x1B6E3C,
              0xFFF3D6,
              0xF4F7FA,
            ])
              InkWell(
                onTap: () => _set(() => set(c)),
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: c == null ? Colors.white : Color(0xFF000000 | c),
                    border: Border.all(
                      color: value == c ? C.accent : Colors.black26,
                      width: value == c ? 3 : 1,
                    ),
                  ),
                  child: c == null
                      ? const Icon(Icons.block, size: 13, color: C.muted)
                      : null,
                ),
              ),
          ],
        ),
      );

  List<Widget> _elementProps(TElement e) {
    final written =
        e.type == ElementType.text ||
        e.type == ElementType.signature ||
        e.type == ElementType.watermark;
    return [
      Text(
        '${e.type.label} — ${e.band.label}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      if (written)
        _Text('النص', e.text, (v) => _set(() => e.text = v), lines: 3),
      if (e.type == ElementType.image || e.type == ElementType.watermark) ...[
        OutlinedButton.icon(
          icon: const Icon(Icons.image_search),
          label: const Text('اختيار صورة'),
          onPressed: () => _chooseImage(e),
        ),
        _number(
          'الشفافية (0 إلى 1)',
          e.opacity,
          (v) => e.opacity = v.clamp(.05, 1),
        ),
      ],
      _pair(
        _number('س (مم)', e.x, (v) => e.x = math.max(0, v)),
        _number('ص (مم)', e.y, (v) => e.y = math.max(0, v)),
      ),
      _pair(
        _number('العرض', e.w, (v) => e.w = v.clamp(1, 500)),
        _number('الارتفاع', e.h, (v) => e.h = v.clamp(.2, 300)),
      ),
      DropdownButtonFormField<Band>(
        key: ValueKey('band-${e.band}'),
        initialValue: e.band,
        decoration: const InputDecoration(labelText: 'القسم'),
        items: [
          for (final b in Band.values)
            DropdownMenuItem(value: b, child: Text(b.label)),
        ],
        onChanged: (b) => _set(() {
          e.band = b!;
          if (m.template.band(b) == 0) m.template.bands[b] = 20;
        }),
      ),
      if (written) ...[
        _number('حجم الخط', e.size, (v) => e.size = v.clamp(4, 96)),
        _check('خط عريض', e.bold, (v) => e.bold = v),
        _check('تسطير', e.underline, (v) => e.underline = v),
        _check('من اليمين إلى اليسار', e.rtl, (v) => e.rtl = v),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'right', label: Text('يمين')),
            ButtonSegment(value: 'center', label: Text('وسط')),
            ButtonSegment(value: 'left', label: Text('يسار')),
          ],
          selected: {e.align},
          onSelectionChanged: (v) => _set(() => e.align = v.first),
        ),
        _check('إخفاء إذا كان فارغاً', e.hideIfEmpty, (v) => e.hideIfEmpty = v),
      ],
      _colors('اللون', e.color, (c) => e.color = c!, false),
      _colors('التعبئة', e.fill, (c) => e.fill = c, true),
      _pair(
        _number('الإطار', e.border, (v) => e.border = v.clamp(0, 10)),
        _number('الحشو (مم)', e.padding, (v) => e.padding = v.clamp(0, 20)),
      ),
      _check('قفل الموضع', e.locked, (v) => e.locked = v),
      _check('إخفاء من الطباعة', e.hidden, (v) => e.hidden = v),
    ];
  }

  List<Widget> _pageProps() {
    final t = m.template;
    final sample = sampleDoc(kind);
    TColumn column(String header) => t.columns.firstWhere(
      (c) => c.header == header,
      orElse: () => TColumn(header),
    );
    void columnSet(String header, void Function(TColumn) change) => _set(() {
      // the list keeps the sample's order; other documents' columns stay
      if (!t.columns.any((c) => c.header == header)) {
        for (final h in sample.headers) {
          if (!t.columns.any((c) => c.header == h)) t.columns.add(TColumn(h));
        }
      }
      change(t.columns.firstWhere((c) => c.header == header));
    });
    return [
      const Text('الصفحة', style: TextStyle(fontWeight: FontWeight.w700)),
      Wrap(
        spacing: 6,
        children: [
          for (final (label, w, h) in const [
            ('A4', 210.0, 297.0),
            ('A4 عرضي', 297.0, 210.0),
            ('A5', 148.0, 210.0),
            ('Letter', 216.0, 279.0),
            ('80 مم', 80.0, 297.0),
            ('58 مم', 58.0, 297.0),
          ])
            ActionChip(
              label: Text(label),
              onPressed: () => _set(() {
                t.width = w;
                t.height = h;
                if (w < 100) t.margin = 3;
              }),
            ),
        ],
      ),
      _pair(
        _number('العرض (مم)', t.width, (v) => t.width = v.clamp(40, 500)),
        _number('الطول (مم)', t.height, (v) => t.height = v.clamp(60, 1000)),
      ),
      _number('الهوامش (مم)', t.margin, (v) => t.margin = v.clamp(0, 40)),
      for (final b in Band.values)
        _number(
          'ارتفاع: ${b.label}',
          t.band(b),
          (v) => t.bands[b] = v.clamp(0, 250),
        ),
      const Divider(),
      const Text('الجدول', style: TextStyle(fontWeight: FontWeight.w700)),
      _number(
        'حجم خط الجدول',
        t.tableSize,
        (v) => t.tableSize = v.clamp(4, 24),
      ),
      _check('تظليل الأسطر بالتناوب', t.stripes, (v) => t.stripes = v),
      _colors('لون العناوين', t.headColor, (c) => t.headColor = c!, false),
      const Text(
        'الأعمدة: الإظهار، العنوان المطبوع، العرض النسبي (0 = تلقائي)',
        style: TextStyle(color: C.muted, fontSize: 12),
      ),
      for (final h in sample.headers)
        Row(
          children: [
            Checkbox(
              value: !column(h).hidden,
              onChanged: (v) => columnSet(h, (c) => c.hidden = !(v ?? true)),
            ),
            Expanded(
              child: _Text(
                h,
                column(h).title,
                (v) => columnSet(h, (c) => c.title = v),
              ),
            ),
            SizedBox(
              width: 56,
              child: _Num(
                'عرض',
                column(h).width,
                (v) => columnSet(h, (c) => c.width = v.clamp(0, 100)),
              ),
            ),
          ],
        ),
    ];
  }
}

/// A text box that reports when it is left or entered, and follows outside
/// changes when it is not being typed in.
class _Text extends StatefulWidget {
  const _Text(this.label, this.value, this.onDone, {this.lines = 1});
  final String label, value;
  final ValueChanged<String> onDone;
  final int lines;

  @override
  State<_Text> createState() => _TextState();
}

class _TextState extends State<_Text> {
  late final _c = TextEditingController(text: widget.value);
  final _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _done();
    });
  }

  void _done() {
    if (_c.text != widget.value) widget.onDone(_c.text);
  }

  @override
  void didUpdateWidget(_Text old) {
    super.didUpdateWidget(old);
    if (!_f.hasFocus && _c.text != widget.value) _c.text = widget.value;
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: TextField(
      controller: _c,
      focusNode: _f,
      minLines: 1,
      maxLines: widget.lines,
      decoration: InputDecoration(labelText: widget.label, isDense: true),
      // live, so what is typed shows on the page at once
      onChanged: widget.onDone,
    ),
  );
}

class _Num extends StatelessWidget {
  const _Num(this.label, this.value, this.onDone);
  final String label;
  final double value;
  final ValueChanged<double> onDone;

  static String _show(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) => _Settled(label, _show(value), (s) {
    final v = double.tryParse(s.replaceAll(',', '.'));
    if (v != null && v.isFinite && _show(v) != _show(value)) onDone(v);
  });
}

/// Like [_Text], but only on leaving or Enter: half a number is not a number.
class _Settled extends StatefulWidget {
  const _Settled(this.label, this.value, this.onDone);
  final String label, value;
  final ValueChanged<String> onDone;

  @override
  State<_Settled> createState() => _SettledState();
}

class _SettledState extends State<_Settled> {
  late final _c = TextEditingController(text: widget.value);
  final _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) widget.onDone(_c.text);
    });
  }

  @override
  void didUpdateWidget(_Settled old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _c.text = widget.value;
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: TextField(
      controller: _c,
      focusNode: _f,
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(labelText: widget.label, isDense: true),
      onSubmitted: widget.onDone,
    ),
  );
}

/// The picture library: choose one, or add a file to it.
class _Pictures extends StatefulWidget {
  const _Pictures(this.store);
  final TemplateStore store;

  @override
  State<_Pictures> createState() => _PicturesState();
}

class _PicturesState extends State<_Pictures> {
  List<Map<String, Object?>>? all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.store.images();
    if (mounted) setState(() => all = r);
  }

  Future<void> _add() => guard(context, () async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg'],
    );
    final f = picked.firstOrNull;
    if (f == null) return;
    await widget.store.addImage(f.name, await f.readAsBytes());
    await _load();
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('مكتبة الصور'),
    content: SizedBox(
      width: 460,
      height: 320,
      child: all == null
          ? const Center(child: CircularProgressIndicator())
          : all!.isEmpty
          ? const Center(
              child: Text('لا صور بعد. أضف شعار المركز أو ختمه (PNG أو JPEG).'),
            )
          : GridView.extent(
              maxCrossAxisExtent: 130,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: [
                for (final r in all!)
                  InkWell(
                    onTap: () => Navigator.pop(context, r['id'] as int),
                    child: Image.memory(
                      r['data'] as Uint8List,
                      fit: BoxFit.contain,
                    ),
                  ),
              ],
            ),
    ),
    actions: [
      TextButton(style: Act.close.quiet, 
        onPressed: () => Navigator.pop(context),
        child: const Text('رجوع'),
      ),
      FilledButton.icon(style: Act.add.filled, 
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: const Text('إضافة صورة'),
        onPressed: _add,
      ),
    ],
  );
}

/// The real output of the template on a made-up document.
class _Preview extends StatefulWidget {
  const _Preview(this.build_);
  final Future<Uint8List> Function() build_;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final Future<List<Uint8List>> pages = _render();

  Future<List<Uint8List>> _render() async {
    final bytes = await widget.build_();
    return [
      await for (final p in Printing.raster(bytes, dpi: 90)) await p.toPng(),
    ];
  }

  @override
  Widget build(BuildContext context) => Dialog(
    child: SizedBox(
      width: 800,
      height: 800,
      child: Column(
        children: [
          Expanded(
            child: ColoredBox(
              color: const Color(0xFFDDE1E7),
              child: FutureBuilder(
                future: pages,
                builder: (_, s) {
                  if (s.hasError) {
                    return Center(child: Text('تعذّرت المعاينة: ${s.error}'));
                  }
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final png in s.data!)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Image.memory(png),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                const Text('عينة ببيانات تجريبية'),
                const Spacer(),
                TextButton(style: Act.close.quiet, 
                  onPressed: () => Navigator.pop(context),
                  child: const Text('إغلاق'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
