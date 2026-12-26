part of 'designer_screen.dart';

/// The page as the elements lie on it. The table is only marked: the preview
/// shows the real one.
extension _Canvas on _DesignerState {
  Widget _page() {
    final t = m.template;
    final margin = t.margin * scale;
    final inner = (t.width - 2 * t.margin) * scale;
    Widget band(Band b) {
      final height = t.band(b) * scale;
      return SizedBox(
        width: inner,
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _update(m.selected.clear),
                child: CustomPaint(painter: _Grid(scale, b.label)),
              ),
            ),
            for (var i = 0; i < t.elements.length; i++)
              if (t.elements[i].band == b) _element(i),
          ],
        ),
      );
    }

    final used =
        t.band(Band.header) +
        t.band(Band.body) +
        t.band(Band.summary) +
        t.band(Band.footer);
    final table = (t.height - 2 * t.margin - used).clamp(12, 1000) * scale;
    // the paper is laid left to right: x is measured from the left edge
    final paper = Container(
      width: t.width * scale,
      padding: EdgeInsets.all(margin),
      decoration: const BoxDecoration(
        color: Colors.white,
        boxShadow: [BoxShadow(blurRadius: 8, color: Colors.black26)],
      ),
      child: Column(
        children: [
          band(Band.header),
          band(Band.body),
          Container(
            width: inner,
            height: table,
            alignment: Alignment.topCenter,
            color: const Color(0x0F1F3A5F),
            child: Container(
              height: 7 * scale,
              color: Color(0xFF000000 | t.headColor),
              alignment: Alignment.center,
              child: Text(
                'الجدول: أسطر المستند',
                textDirection: TextDirection.rtl,
                style: TextStyle(color: Colors.white, fontSize: 3 * scale),
              ),
            ),
          ),
          band(Band.summary),
          band(Band.footer),
        ],
      ),
    );
    // millimetres from the margin, where the elements measure from
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(left: 18 + margin),
            child: CustomPaint(
              size: Size(inner, 16),
              painter: _Ruler(scale, across: true),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: margin, right: 2),
                child: CustomPaint(
                  size: Size(16, (t.height - 2 * t.margin) * scale),
                  painter: _Ruler(scale, across: false),
                ),
              ),
              paper,
            ],
          ),
        ],
      ),
    );
  }

  Widget _element(int i) {
    final e = m.template.elements[i];
    final on = m.selected.contains(i);
    // a font size is in points: 0.353 mm each
    final fontSize = e.size * .353 * scale;
    final ink = Color(0xFF000000 | e.color);
    Widget body = switch (e.type) {
      ElementType.text || ElementType.watermark => Text(
        e.text.replaceAllMapped(
          RegExp(r'\{\{\s*([a-z.]+)\s*\}\}'),
          (x) => '«${fieldLabels[x[1]] ?? x[1]}»',
        ),
        textDirection: e.rtl ? TextDirection.rtl : TextDirection.ltr,
        textAlign: switch (e.align) {
          'center' => TextAlign.center,
          'left' => TextAlign.left,
          _ => TextAlign.right,
        },
        style: TextStyle(
          fontSize: fontSize,
          color: ink,
          fontWeight: e.bold ? FontWeight.w800 : FontWeight.w400,
          decoration: e.underline ? TextDecoration.underline : null,
        ),
      ),
      ElementType.image =>
        pictures[e.asset] == null
            ? const Icon(Icons.image_outlined, color: C.muted)
            : Image.memory(pictures[e.asset]!, fit: BoxFit.contain),
      ElementType.line => ColoredBox(color: ink),
      ElementType.rect => const SizedBox(),
      ElementType.qr => const FittedBox(child: Icon(Icons.qr_code_2)),
      ElementType.barcode => const FittedBox(
        fit: BoxFit.fill,
        child: Icon(Icons.view_week),
      ),
      ElementType.signature => Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Container(height: 1, color: ink),
          Text(
            e.text,
            textDirection: TextDirection.rtl,
            style: TextStyle(fontSize: fontSize, color: ink),
          ),
        ],
      ),
    };
    body = Opacity(
      opacity: e.hidden ? .2 : (e.type == ElementType.watermark ? .35 : 1),
      child: Container(
        padding: EdgeInsets.all(e.padding * scale),
        decoration: BoxDecoration(
          color: e.fill == null ? null : Color(0xFF000000 | e.fill!),
          border: e.border == 0
              ? null
              : Border.all(color: ink, width: e.border * .353 * scale),
        ),
        child: ClipRect(child: body),
      ),
    );
    return Positioned(
      key: ValueKey('el-$i'),
      left: e.x * scale,
      top: e.y * scale,
      width: e.w * scale,
      // a hairline still has something to take hold of
      height: math.max(e.h * scale, 4),
      child: MouseRegion(
        cursor: e.locked ? SystemMouseCursors.basic : SystemMouseCursors.move,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _pick(i),
          onPanStart: (_) => _dragStart(i),
          onPanUpdate: (d) => _dragBy(d.delta / scale),
          onPanEnd: (_) => _dragEnd(),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: body),
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: on ? C.accent : const Color(0x33000000),
                        width: on ? 1.6 : .6,
                      ),
                    ),
                  ),
                ),
              ),
              if (on && !e.locked)
                Positioned(
                  right: -5,
                  bottom: -5,
                  width: 11,
                  height: 11,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeDownRight,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) {
                        m.mark();
                        _size = Size(e.w, e.h);
                      },
                      onPanUpdate: (d) => _update(() {
                        _size = Size(
                          _size!.width + d.delta.dx / scale,
                          _size!.height + d.delta.dy / scale,
                        );
                        e.w = math.max(2, m.snapped(_size!.width));
                        e.h = e.type == ElementType.line
                            ? e.h
                            : math.max(2, m.snapped(_size!.height));
                      }),
                      child: const ColoredBox(color: C.accent),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A line every five millimetres, and the band's name.
class _Grid extends CustomPainter {
  _Grid(this.scale, this.name);
  final double scale;
  final String name;

  @override
  void paint(Canvas canvas, Size size) {
    final faint = Paint()..color = const Color(0x14000000);
    for (var x = 0.0; x <= size.width; x += 5 * scale) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), faint);
    }
    for (var y = 0.0; y <= size.height; y += 5 * scale) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), faint);
    }
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x441F3A5F),
    );
    if (size.height > 12) {
      final label = TextPainter(
        textDirection: TextDirection.rtl,
        text: TextSpan(
          text: name,
          style: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 9,
            color: Color(0x881F3A5F),
          ),
        ),
      )..layout();
      label.paint(canvas, const Offset(2, 1));
      label.dispose();
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.scale != scale || old.name != name;
}

/// Ticks every five millimetres, numbered every twenty.
class _Ruler extends CustomPainter {
  _Ruler(this.scale, {required this.across});
  final double scale;
  final bool across;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()..color = const Color(0x99000000);
    final length = across ? size.width : size.height;
    for (var mm = 0; mm * scale <= length; mm += 5) {
      final at = mm * scale;
      final tick = mm % 20 == 0 ? 7.0 : 4.0;
      canvas.drawLine(
        across ? Offset(at, 16 - tick) : Offset(16 - tick, at),
        across ? Offset(at, 16) : Offset(16, at),
        ink,
      );
      if (mm % 20 != 0) continue;
      final label = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: '$mm',
          style: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 8,
            color: Color(0xCC000000),
          ),
        ),
      )..layout();
      label.paint(canvas, across ? Offset(at + 1, 0) : Offset(0, at + 1));
      label.dispose();
    }
  }

  @override
  bool shouldRepaint(_Ruler old) => old.scale != scale;
}
