// What the designer is editing: the template, the chosen elements and the
// steps that can be undone. No widgets here.
import '../../core/printing/export_service.dart';
import '../../core/printing/template.dart';

enum Edge { left, right, centre, top, bottom, middle }

class DesignerModel {
  DesignerModel(this.template);
  Template template;

  /// Indexes into the template's elements.
  final selected = <int>{};
  final _undo = <String>[];
  final _redo = <String>[];
  List<TElement> _clipboard = [];

  /// The grid elements settle on, in millimetres.
  double snap = 1;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get changed => _undo.isNotEmpty;

  List<TElement> get chosen => [
    for (final i in selected.toList()..sort())
      if (i < template.elements.length) template.elements[i],
  ];

  List<TElement> get movable => [
    for (final e in chosen)
      if (!e.locked) e,
  ];

  double snapped(double v) => snap <= 0 ? v : (v / snap).roundToDouble() * snap;

  /// Call before a change, so it can be taken back.
  void mark() {
    final now = template.encode();
    if (_undo.isEmpty || _undo.last != now) _undo.add(now);
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  void undo() => _step(_undo, _redo);
  void redo() => _step(_redo, _undo);

  void _step(List<String> from, List<String> to) {
    if (from.isEmpty) return;
    to.add(template.encode());
    template = Template.decode(from.removeLast());
    selected.removeWhere((i) => i >= template.elements.length);
  }

  void add(ElementType type, Band band) {
    mark();
    if (template.band(band) == 0) template.bands[band] = 20;
    final line = type == ElementType.line;
    template.elements.add(
      TElement(
        type: type,
        band: band,
        x: 0,
        y: 0,
        w: switch (type) {
          ElementType.qr => 25,
          ElementType.image => 30,
          ElementType.watermark => 120,
          _ => 60,
        },
        h: switch (type) {
          ElementType.qr => 25,
          ElementType.image || ElementType.rect => 20,
          ElementType.signature => 14,
          _ => line ? .6 : 7,
        },
        text: switch (type) {
          ElementType.text => 'نص',
          ElementType.signature => 'التوقيع',
          ElementType.watermark => 'نسخة',
          _ => '',
        },
        size: type == ElementType.watermark ? 60 : 10,
        color: type == ElementType.watermark ? 0x888888 : 0,
        opacity: type == ElementType.watermark ? .15 : 1,
        align: type == ElementType.signature ? 'center' : 'right',
        border: type == ElementType.rect ? .8 : 0,
      ),
    );
    selected
      ..clear()
      ..add(template.elements.length - 1);
  }

  void move(double dx, double dy) {
    for (final e in movable) {
      final wide = template.width - 2 * template.margin - e.w;
      e.x = (e.x + dx).clamp(0, wide < 0 ? 0 : wide);
      e.y = (e.y + dy).clamp(0, 250);
    }
  }

  void delete() {
    if (movable.isEmpty) return;
    mark();
    final gone = movable.toSet();
    template.elements.removeWhere(gone.contains);
    selected.clear();
  }

  void copy() => _clipboard = [for (final e in chosen) e.copy()];

  void paste() {
    if (_clipboard.isEmpty) return;
    mark();
    selected.clear();
    for (final e in _clipboard) {
      final c = e.copy()
        ..locked = false
        ..x += 3
        ..y += 3;
      template.elements.add(c);
      selected.add(template.elements.length - 1);
    }
  }

  void duplicate() {
    copy();
    paste();
  }

  void selectAll() =>
      selected.addAll([for (var i = 0; i < template.elements.length; i++) i]);

  /// Lines the chosen ones up with each other, or a single one with the page.
  void align(Edge edge) {
    final es = movable;
    if (es.isEmpty) return;
    mark();
    final page = es.length == 1;
    final inner = template.width - 2 * template.margin;
    double least(double Function(TElement) f) =>
        es.map(f).reduce((a, b) => a < b ? a : b);
    double most(double Function(TElement) f) =>
        es.map(f).reduce((a, b) => a > b ? a : b);
    final left = page ? 0.0 : least((e) => e.x),
        right = page ? inner : most((e) => e.x + e.w);
    final top = page ? 0.0 : least((e) => e.y),
        bottom = page ? template.band(es.first.band) : most((e) => e.y + e.h);
    for (final e in es) {
      switch (edge) {
        case Edge.left:
          e.x = left;
        case Edge.right:
          e.x = right - e.w;
        case Edge.centre:
          e.x = (left + right - e.w) / 2;
        case Edge.top:
          e.y = top;
        case Edge.bottom:
          e.y = bottom - e.h;
        case Edge.middle:
          e.y = (top + bottom - e.h) / 2;
      }
      if (e.x < 0) e.x = 0;
      if (e.y < 0) e.y = 0;
    }
  }

  /// Equal gaps between three or more.
  void distribute({required bool across}) {
    final es = movable
      ..sort((a, b) => across ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    if (es.length < 3) return;
    mark();
    double at(TElement e) => across ? e.x : e.y;
    double size(TElement e) => across ? e.w : e.h;
    final span = at(es.last) + size(es.last) - at(es.first);
    final gap = (span - es.fold(0.0, (a, e) => a + size(e))) / (es.length - 1);
    var next = at(es.first);
    for (final e in es) {
      across ? e.x = next : e.y = next;
      next += size(e) + gap;
    }
  }

  /// Later elements are drawn over earlier ones.
  void raise({required bool front}) {
    final es = chosen;
    if (es.isEmpty) return;
    mark();
    template.elements.removeWhere(es.contains);
    template.elements.insertAll(front ? template.elements.length : 0, es);
    selected
      ..clear()
      ..addAll([for (final e in es) template.elements.indexOf(e)]);
  }
}

/// A made-up document to preview a template with, shaped like its kind.
TableDoc sampleDoc(String kind, {int rows = 6}) {
  final statement = kind == 'كشف حساب';
  final voucher = kind.startsWith('سند');
  final headers = statement
      ? ['التاريخ', 'المستند', 'البيان', 'مدين', 'دائن', 'الرصيد', 'له/عليه']
      : (voucher
            ? ['#', 'البيان', 'المبلغ']
            : ['#', 'المادة', 'الوحدة', 'الكمية', 'السعر', 'الإجمالي']);
  final title = kind == '*' ? 'فاتورة مبيعات' : kind;
  return TableDoc(
    title: '$title رقم 2026-1 (عينة)',
    subtitle: '',
    info: const ['التاريخ: 2026-01-15', 'الزبون: زبون تجريبي', 'العملة: USD'],
    headers: headers,
    rows: [
      for (var i = 1; i <= rows; i++)
        statement
            ? [
                '2026-01-15',
                'فا-مب 2026-$i',
                'بيان تجريبي',
                '10.00',
                '',
                '${i * 10}.00',
                'عليه',
              ]
            : (voucher
                  ? ['$i', 'دفعة تجريبية', '10.00']
                  : ['$i', 'مادة تجريبية $i', 'م³', '2', '5.00', '10.00']),
    ],
    totals: [
      '',
      'المجموع',
      for (var i = 2; i < headers.length; i++)
        i == headers.length - 1 || statement && i == 3 ? '${rows * 10}.00' : '',
    ],
    footer: const ['المبلغ الإجمالي: 60.00 USD'],
    numeric: {
      for (var i = 0; i < headers.length; i++)
        if (const {
          'مدين',
          'دائن',
          'الرصيد',
          'المبلغ',
          'الكمية',
          'السعر',
          'الإجمالي',
        }.contains(headers[i]))
          i,
    },
    fields: const {
      'document.number': '2026-1',
      'document.date': '2026-01-15',
      'document.words': 'فقط ستون دولار أمريكي لا غير',
      'customer.name': 'زبون تجريبي',
    },
  );
}
