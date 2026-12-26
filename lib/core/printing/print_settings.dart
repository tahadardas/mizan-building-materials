// How one kind of document goes onto paper, remembered per kind.
import 'dart:convert';

import 'package:pdf/pdf.dart';

enum Paper {
  a4('A4', 210, 297),
  a5('A5', 148, 210),
  letter('Letter', 216, 279),
  roll80('حراري 80 مم', 80, 297),
  roll58('حراري 58 مم', 58, 297),
  custom('مقاس مخصص', 210, 297);

  const Paper(this.label, this.width, this.height);
  final String label;

  /// Millimetres, upright.
  final double width, height;
  bool get roll => this == roll80 || this == roll58;
}

class PrintSettings {
  PrintSettings({
    this.paper = Paper.a4,
    this.landscape,
    this.marginMm = 10,
    this.grayscale = false,
    this.copies = 1,
    this.pages = '',
    this.printer,
    this.widthMm = 210,
    this.heightMm = 297,
    this.template,
  });

  /// A chosen template; null takes the kind's default, 0 the built-in layout.
  int? template;

  Paper paper;

  /// Null leaves it to the document: wide tables print sideways.
  bool? landscape;
  double marginMm, widthMm, heightMm;
  bool grayscale;
  int copies;

  /// '1-3,5'; empty prints everything.
  String pages;
  String? printer;

  PdfPageFormat format({required bool wide}) {
    final w = paper == Paper.custom ? widthMm : paper.width,
        h = paper == Paper.custom ? heightMm : paper.height;
    // a roll cannot turn, and has no room for margins
    final margin = (paper.roll ? 2.0 : marginMm) * PdfPageFormat.mm;
    final upright = PdfPageFormat(
      w * PdfPageFormat.mm,
      h * PdfPageFormat.mm,
      marginAll: margin,
    );
    return !paper.roll && (landscape ?? wide) ? upright.landscape : upright;
  }

  /// The zero-based pages asked for out of [count]; null means all of them.
  List<int>? selected(int count) {
    if (pages.trim().isEmpty) return null;
    final out = <int>{};
    for (final part in pages.split(RegExp('[,،]'))) {
      final m = RegExp(r'^\s*(\d+)\s*(?:-\s*(\d+)\s*)?$').firstMatch(part);
      if (m == null) return null;
      final a = int.parse(m[1]!), b = int.parse(m[2] ?? m[1]!);
      for (var p = a; p <= b && p <= count; p++) {
        if (p > 0) out.add(p - 1);
      }
    }
    return out.toList()..sort();
  }

  String encode() => jsonEncode({
    'paper': paper.name,
    'landscape': landscape,
    'margin': marginMm,
    'gray': grayscale,
    'copies': copies,
    'printer': printer,
    'w': widthMm,
    'h': heightMm,
    'template': template,
  });

  static PrintSettings decode(String s) {
    final p = PrintSettings();
    if (s.isEmpty) return p;
    try {
      final j = jsonDecode(s) as Map<String, Object?>;
      p.paper = Paper.values.asNameMap()[j['paper']] ?? Paper.a4;
      p.landscape = j['landscape'] as bool?;
      p.marginMm = (j['margin'] as num).toDouble().clamp(0, 40);
      p.grayscale = j['gray'] == true;
      p.copies = (j['copies'] as int).clamp(1, 20);
      p.printer = j['printer'] as String?;
      p.template = j['template'] as int?;
      p.widthMm = (j['w'] as num).toDouble().clamp(40, 500);
      p.heightMm = (j['h'] as num).toDouble().clamp(60, 1000);
    } catch (_) {
      return PrintSettings();
    }
    return p;
  }
}
