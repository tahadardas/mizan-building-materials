part of 'export_service.dart';

/// What a template needs besides the document: itself, its pictures and the
/// values the program knows. All plain data, so it crosses to another isolate.
typedef PrintTemplate = ({String json, Map<int, Uint8List> assets});

const _mm = PdfPageFormat.mm;

/// The values a text element may name, for [d].
Map<String, String> templateFields(
  TableDoc d,
  Letterhead head,
  String printed,
) => {
  'company.name': head.name,
  'company.address': head.address,
  'company.phone': head.phone,
  'document.title': d.title,
  'document.subtitle': d.subtitle,
  'document.info': d.info.join('\n'),
  'document.footer': d.footer.join('\n'),
  'document.total': d.totals == null || d.totals!.isEmpty
      ? ''
      : d.totals!.lastWhere((c) => c.isNotEmpty, orElse: () => ''),
  'print.date': printed,
  ...d.fields,
};

/// The document's columns the template shows, with their heading and width.
List<({int at, String title, double width})> _templateColumns(
  Template t,
  TableDoc d,
) {
  final out = [
    for (final c in t.columns)
      if (!c.hidden && d.headers.contains(c.header))
        (
          at: d.headers.indexOf(c.header),
          title: c.title.isEmpty ? c.header : c.title,
          width: c.width == 0
              ? _weight(d, d.headers.indexOf(c.header))
              : c.width,
        ),
  ];
  return out.isNotEmpty
      ? out
      : [
          for (var i = 0; i < d.headers.length; i++)
            (at: i, title: d.headers[i], width: _weight(d, i)),
        ];
}

Future<Uint8List> _buildTemplate(
  (Uint8List, TableDoc, Letterhead, String, String, Map<int, Uint8List>) a,
) async {
  final (fontBytes, d, head, options, json, assets) = a;
  final font = pw.Font.ttf(fontBytes.buffer.asByteData());
  final set = PrintSettings.decode(options);
  final t = Template.decode(json);
  PdfColor color(int rgb) {
    final c = PdfColor.fromInt(0xFF000000 | rgb);
    if (!set.grayscale) return c;
    final l = .3 * c.red + .59 * c.green + .11 * c.blue;
    return PdfColor(l, l, l);
  }

  final values = templateFields(d, head, _stamp());
  final inner = t.width - 2 * t.margin;
  final format = PdfPageFormat(
    t.width * _mm,
    t.height * _mm,
    marginAll: t.margin * _mm,
  );

  pw.Widget? element(TElement e, Map<String, String> fields) {
    final ink = color(e.color);
    final style = pw.TextStyle(
      font: font,
      fontSize: e.size,
      color: ink,
      decoration: e.underline ? pw.TextDecoration.underline : null,
    );
    final align = switch (e.align) {
      'center' => pw.TextAlign.center,
      'left' => pw.TextAlign.left,
      _ => pw.TextAlign.right,
    };
    pw.Widget? content;
    switch (e.type) {
      case ElementType.text:
        final value = fill(e.text, fields);
        if (value.trim().isEmpty) {
          if (e.hideIfEmpty) return null;
          content = pw.SizedBox();
          break;
        }
        content = pw.Column(
          crossAxisAlignment: switch (e.align) {
            'center' => pw.CrossAxisAlignment.center,
            'left' => pw.CrossAxisAlignment.start,
            _ => pw.CrossAxisAlignment.end,
          },
          children: [
            for (final line in value.split('\n'))
              e.bold
                  ? _boldText(
                      line,
                      style,
                      align: switch (e.align) {
                        'center' => pw.WrapAlignment.center,
                        'left' => pw.WrapAlignment.end,
                        _ => pw.WrapAlignment.start,
                      },
                    )
                  : _pdfText(
                      line,
                      style: style,
                      align: align,
                      direction: e.rtl
                          ? pw.TextDirection.rtl
                          : pw.TextDirection.ltr,
                    ),
          ],
        );
      case ElementType.image:
        final bytes = assets[e.asset];
        if (bytes == null) return null;
        content = pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.contain);
      case ElementType.line:
        content = pw.Container(color: ink);
      case ElementType.rect:
        content = pw.SizedBox();
      case ElementType.qr:
        final data = fields['document.qr'] ?? '';
        if (data.isEmpty) return null;
        content = pw.BarcodeWidget(
          barcode: pw.Barcode.qrCode(),
          data: data,
          drawText: false,
          color: PdfColors.black,
        );
      case ElementType.barcode:
        // the format carries Latin letters and digits only
        final data = (fields['document.number'] ?? '').replaceAll(
          RegExp(r'[^\x20-\x7E]'),
          '',
        );
        if (data.isEmpty) return null;
        content = pw.BarcodeWidget(
          barcode: pw.Barcode.code128(),
          data: data,
          drawText: false,
          color: ink,
        );
      case ElementType.signature:
        content = pw.Column(
          children: [
            pw.Spacer(),
            pw.Container(height: .6, color: ink),
            pw.SizedBox(height: 2),
            _pdfText(fill(e.text, fields), style: style),
          ],
        );
      case ElementType.watermark:
        return null;
    }
    final plain = e.type == ElementType.line;
    pw.Widget box = pw.Container(
      width: e.w * _mm,
      // text takes the height it needs, the rest exactly its box
      height: e.type == ElementType.text ? null : e.h * _mm,
      padding: plain ? null : pw.EdgeInsets.all(e.padding * _mm),
      decoration: e.fill == null && e.border == 0
          ? null
          : pw.BoxDecoration(
              color: e.fill == null ? null : color(e.fill!),
              border: e.border == 0
                  ? null
                  : pw.Border.all(color: ink, width: e.border),
            ),
      child: content,
    );
    if (e.opacity < 1) box = pw.Opacity(opacity: e.opacity, child: box);
    return box;
  }

  /// One band: its elements where the template puts them. A text longer than
  /// its box pushes what lies below it, and the band grows with it.
  pw.Widget band(Band b, Map<String, String> fields) {
    final items = [
      for (final e in t.elements)
        if (e.band == b && !e.hidden && e.type != ElementType.watermark) e,
    ]..sort((x, y) => x.y.compareTo(y.y));
    final pushed = <(double, double)>[];
    var height = t.band(b);
    final placed = <pw.Widget>[];
    for (final e in items) {
      var shift = 0.0;
      for (final (from, extra) in pushed) {
        if (e.y >= from && extra > shift) shift = extra;
      }
      final child = element(e, fields);
      if (child == null) continue;
      var tall = e.h;
      if (e.type == ElementType.text) {
        final wide = (e.w - 2 * e.padding) * _mm;
        var lines = 0;
        for (final l in fill(e.text, fields).split('\n')) {
          lines += (l.length * e.size * .5 / wide).ceil().clamp(1, 40);
        }
        final need = lines * e.size * 1.65 / _mm + 2 * e.padding;
        if (need > tall) {
          pushed.add((e.y + e.h - .5, need - e.h + shift));
          tall = need;
        }
      }
      final bottom = e.y + shift + tall;
      if (bottom > height) height = bottom;
      placed.add(
        pw.Positioned(left: e.x * _mm, top: (e.y + shift) * _mm, child: child),
      );
    }
    return pw.SizedBox(
      width: inner * _mm,
      height: height * _mm,
      child: pw.Stack(children: placed),
    );
  }

  final columns = _templateColumns(t, d);
  final size = t.tableSize;
  final cellStyle = pw.TextStyle(font: font, fontSize: size);
  final rule = color(0xC9D2DD), head_ = color(t.headColor);
  PdfColor inkOf(String v, int at) {
    final ink = at < d.headers.length ? moneyInk(d.headers[at], v) : null;
    return ink == null ? PdfColors.black : color(ink);
  }

  pw.Widget cell(String v, int at, {bool bold = false, bool top = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1.8),
        child: bold || top
            ? _boldText(
                v,
                cellStyle.copyWith(
                  color: top ? PdfColors.white : inkOf(v, at),
                ),
                align: top
                    ? pw.WrapAlignment.center
                    : (d.numeric.contains(at)
                          ? pw.WrapAlignment.end
                          : pw.WrapAlignment.start),
              )
            : _pdfText(
                v,
                style: cellStyle.copyWith(color: inkOf(v, at)),
                direction: d.numeric.contains(at)
                    ? pw.TextDirection.ltr
                    : pw.TextDirection.rtl,
                align: d.numeric.contains(at)
                    ? pw.TextAlign.left
                    : pw.TextAlign.right,
              ),
      );
  // right to left: the first column is the rightmost
  final physical = columns.reversed.toList();
  List<pw.Widget> cells(
    List<String> r, {
    bool bold = false,
    bool top = false,
  }) => [
    for (final c in physical)
      cell(
        top ? c.title : (c.at < r.length ? r[c.at] : ''),
        c.at,
        bold: bold,
        top: top,
      ),
  ];
  final table = pw.Table(
    border: pw.TableBorder.all(color: rule, width: .5),
    columnWidths: {
      for (var i = 0; i < physical.length; i++)
        i: pw.FlexColumnWidth(physical[i].width),
    },
    children: [
      pw.TableRow(
        repeat: true,
        decoration: pw.BoxDecoration(color: head_),
        children: cells(const [], top: true),
      ),
      for (var i = 0; i < d.rows.length; i++)
        pw.TableRow(
          decoration: pw.BoxDecoration(
            color: d.strong.contains(i)
                ? color(0xFFF3D6)
                : (t.stripes && i.isOdd ? color(0xF4F7FA) : PdfColors.white),
          ),
          children: cells(d.rows[i], bold: d.strong.contains(i)),
        ),
      if (d.totals != null)
        pw.TableRow(
          decoration: pw.BoxDecoration(color: color(0xDCE6F2)),
          children: cells(d.totals!, bold: true),
        ),
    ],
  );

  final marks = [
    for (final e in t.elements)
      if (e.type == ElementType.watermark && !e.hidden) e,
  ];
  final doc = pw.Document(title: d.title, author: head.name);
  doc.addPage(
    pw.MultiPage(
      maxPages: 500,
      pageTheme: pw.PageTheme(
        pageFormat: format,
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: font),
        // over everything, so no element can hide it
        buildForeground: (values['document.mark'] ?? '').isEmpty
            ? null
            : (_) => pw.FullPage(
                ignoreMargins: true,
                child: pw.Align(
                  alignment: pw.Alignment.topCenter,
                  child: pw.Container(
                    margin: const pw.EdgeInsets.only(top: 4),
                    padding: const pw.EdgeInsets.all(3),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.white,
                      border: pw.Border.all(width: 1),
                    ),
                    child: _pdfText(
                      values['document.mark']!,
                      style: pw.TextStyle(font: font, fontSize: 11),
                    ),
                  ),
                ),
              ),
        buildBackground: marks.isEmpty
            ? null
            : (_) => pw.FullPage(
                ignoreMargins: true,
                child: pw.Center(
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      for (final e in marks)
                        pw.Opacity(
                          opacity: e.opacity,
                          child: assets[e.asset] != null
                              ? pw.Image(
                                  pw.MemoryImage(assets[e.asset]!),
                                  width: e.w * _mm,
                                )
                              : _pdfText(
                                  fill(e.text, values),
                                  style: pw.TextStyle(
                                    font: font,
                                    fontSize: e.size,
                                    color: color(e.color),
                                  ),
                                ),
                        ),
                    ],
                  ),
                ),
              ),
      ),
      header: t.band(Band.header) == 0
          ? null
          : (c) => band(Band.header, {
              ...values,
              'page': '${c.pageNumber}',
              'pages': '${c.pagesCount}',
            }),
      footer: t.band(Band.footer) == 0
          ? null
          : (c) => band(Band.footer, {
              ...values,
              'page': '${c.pageNumber}',
              'pages': '${c.pagesCount}',
            }),
      build: (_) => [
        band(Band.body, values),
        table,
        band(Band.summary, values),
      ],
    ),
  );
  return doc.save();
}
