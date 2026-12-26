import 'dart:math' as math;
import '../permissions/permissions.dart';
import 'commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import 'common.dart';

enum CT { text, money, qty, date, int_, status, bool_ }

class Col {
  const Col(
    this.title,
    this.key, {
    this.flex = 1,
    this.type = CT.text,
    this.curKey,
    this.fmt,
    this.width,
  });
  final String title, key;
  final int flex;
  final CT type;
  final String? curKey;
  final String Function(DRow)? fmt;
  final double? width;

  String text(DRow r) {
    if (fmt != null) return fmt!(r);
    final v = r[key];
    if (v == null) return '';
    switch (type) {
      case CT.money:
        return fmtMoney(
          v as int,
          curKey == null ? null : r[curKey!] as String?,
        );
      case CT.qty:
        return Fx.qty(v as int);
      case CT.status:
        return statusLabel('$v');
      case CT.bool_:
        return v == 1 ? 'نعم' : 'لا';
      default:
        return '$v';
    }
  }

  bool get numeric => type == CT.money || type == CT.qty || type == CT.int_;
}

class MenuAct {
  const MenuAct(this.label, this.run, {this.icon, this.when, this.cmd});

  /// The command this action is; its shortcut runs exactly this action.
  final Cmd? cmd;
  final String label;
  final void Function(DRow r) run;
  final IconData? icon;
  final bool Function(DRow r)? when;
}

class DataGrid extends StatefulWidget {
  const DataGrid({
    super.key,
    required this.cols,
    required this.rows,
    this.onOpen,
    this.menu = const [],
    this.empty = 'لا توجد بيانات',
    this.footer,
    this.dense = false,
    this.rowColor,
    this.ruled = false,
    this.copyModule,
    this.copyNeeds = const {},
    this.detail,
  });

  /// Draws a row marked `_line`: a sub-line of the record above it, carrying
  /// that record's fields so that opening it opens the record.
  final Widget Function(DRow r)? detail;
  final Color? Function(DRow r)? rowColor;

  /// Lines between the columns, as in a ledger. A row marked `_strong` is a
  /// previous-balance or total line.
  final bool ruled;

  /// Access scope of the data shown; copying re-checks the LIVE session
  /// against it through [copyAuthorizer] (hiding a menu item is not security).
  final String? copyModule;
  final Set<String> copyNeeds;
  static Future<void> Function(String? module, Set<String> needs)?
  copyAuthorizer;
  final List<Col> cols;
  final List<DRow> rows;
  final void Function(DRow r)? onOpen;
  final List<MenuAct> menu;
  final String empty;
  final DRow? footer;
  final bool dense;

  @override
  State<DataGrid> createState() => _DataGridState();
}

class _DataGridState extends State<DataGrid> {
  int _sel = -1;
  int _hover = -1;
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _side = ScrollController();

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    _side.dispose();
    super.dispose();
  }

  double get _rowHeight => widget.dense ? 30 : 36;

  /// What identifies a record across searches, filters and reloads.
  static Object _id(DRow r) => r['id'] == null && r['source_id'] == null
      ? r.values.join('|')
      : '${r['source_type']}|${r['source_id']}|${r['id']}|${r['_line']}';

  @override
  void didUpdateWidget(DataGrid old) {
    super.didUpdateWidget(old);
    _hover = -1;
    if (_sel < 0 || _sel >= old.rows.length) {
      _sel = -1;
      return;
    }
    // the same record; if it was removed, its nearest surviving neighbour; a
    // list with none of them (another search) selects nothing
    final at = <Object, int>{
      for (var i = 0; i < widget.rows.length; i++) _id(widget.rows[i]): i,
    };
    final was = _sel;
    _sel = -1;
    for (var d = 0; d < old.rows.length && _sel < 0; d++) {
      for (final j in [was + d, was - d]) {
        if (j >= 0 && j < old.rows.length && at[_id(old.rows[j])] != null) {
          _sel = at[_id(old.rows[j])]!;
          break;
        }
      }
    }
  }

  void _select(int i) {
    if (widget.rows.isEmpty) return;
    setState(() => _sel = i.clamp(0, widget.rows.length - 1));
    if (!_scroll.hasClients) return;
    // scroll just enough to keep the selection visible
    final top = _sel * _rowHeight, p = _scroll.position;
    final to = top < p.pixels
        ? top
        : (top + _rowHeight > p.pixels + p.viewportDimension
              ? top + _rowHeight - p.viewportDimension
              : p.pixels);
    if (to != p.pixels) {
      _scroll.jumpTo(to.clamp(0, p.maxScrollExtent));
    }
  }

  void _open(DRow r) => widget.onOpen?.call(r);

  String _rowText(DRow r) => r['_line'] != null
      ? '${r['_text']}'
      : widget.cols.map((c) => c.text(r)).join('\t');

  Widget _cell(Col c, DRow r, {bool head = false, bool bold = false}) {
    final t = head ? c.title : c.text(r);
    final style = TextStyle(
      fontSize: head ? 12 : 13,
      height: head ? 1.25 : null,
      fontWeight: head || bold ? FontWeight.w700 : FontWeight.w400,
      color: head
          ? Colors.white
          : ((c.type == CT.status && r[c.key] == 'cancelled') ||
                    (c.numeric && t.trimLeft().startsWith('-'))
                ? C.danger
                : C.text),
    );
    Widget w = Text(
      head || c.numeric ? t : bidi(t),
      style: style,
      overflow: TextOverflow.ellipsis,
      // a long heading wraps instead of losing its end
      maxLines: head ? 2 : 1,
      textAlign: head && c.numeric ? TextAlign.end : null,
    );
    if (c.numeric && !head) {
      // part of an amount is a wrong amount: it shrinks rather than losing
      // digits
      w = Directionality(
        textDirection: TextDirection.ltr,
        child: FittedBox(fit: BoxFit.scaleDown, child: w),
      );
    }
    final align = c.numeric
        ? AlignmentDirectional.centerEnd
        : AlignmentDirectional.centerStart;
    final padded = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Align(
        alignment: align,
        child: Tooltip(
          message: head ? '' : t,
          waitDuration: const Duration(milliseconds: 600),
          child: w,
        ),
      ),
    );
    final box = !widget.ruled
        ? padded
        : DecoratedBox(
            decoration: const BoxDecoration(
              border: BorderDirectional(start: BorderSide(color: C.line)),
            ),
            position: DecorationPosition.foreground,
            child: SizedBox(height: double.infinity, child: padded),
          );
    return c.width != null
        ? SizedBox(width: c.width, child: box)
        : Expanded(flex: c.flex, child: box);
  }

  void _menu(Offset pos, DRow r) {
    final acts = widget.menu.where((m) => m.when?.call(r) ?? true).toList();
    final items = <PopupMenuEntry<int>>[
      if (widget.onOpen != null)
        const PopupMenuItem(
          value: -2,
          height: 36,
          child: Row(
            children: [
              Icon(Icons.open_in_new, size: 18),
              SizedBox(width: 8),
              Text('فتح'),
            ],
          ),
        ),
      for (var i = 0; i < acts.length; i++)
        PopupMenuItem(
          value: i,
          height: 36,
          child: Row(
            children: [
              if (acts[i].icon != null) ...[
                Icon(acts[i].icon, size: 18),
                const SizedBox(width: 8),
              ],
              Text(acts[i].label),
            ],
          ),
        ),
      const PopupMenuItem(
        value: -1,
        height: 36,
        child: Row(
          children: [
            Icon(Icons.copy, size: 18),
            SizedBox(width: 8),
            Text('نسخ السطر'),
          ],
        ),
      ),
    ];
    final area = Overlay.of(context).context.findRenderObject()! as RenderBox;
    showMenu<int>(
      context: context,
      // inside the window, whichever edge the click is near
      position: RelativeRect.fromRect(
        area.globalToLocal(pos) & Size.zero,
        Offset.zero & area.size,
      ),
      items: items,
    ).then((v) {
      if (v == null || !mounted) return;
      if (v == -2) {
        _open(r);
      } else if (v == -1) {
        _copy(_rowText(r), 'تم نسخ السطر');
      } else {
        acts[v].run(r);
      }
    });
  }

  Future<void> _copy(String txt, String done) async {
    // fail closed: a grid that does not say what it shows cannot be copied
    if (widget.copyModule == null && widget.copyNeeds.isEmpty) {
      toast(context, 'النسخ غير متاح لهذه القائمة', error: true);
      return;
    }
    try {
      final check = DataGrid.copyAuthorizer;
      if (check == null && widget.copyModule != null) {
        throw PermissionDenied('${widget.copyModule}:export');
      }
      await check?.call(widget.copyModule, widget.copyNeeds);
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: stripBidi(txt)));
    if (mounted) toast(context, done);
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final rows = widget.rows, k = e.logicalKey;
    if (HardwareKeyboard.instance.isControlPressed &&
        (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.pageUp)) {
      return KeyEventResult.ignored;
    }
    final valid = _sel >= 0 && _sel < rows.length;
    final page = _scroll.hasClients
        ? (_scroll.position.viewportDimension / _rowHeight).floor() - 1
        : 10;
    final to = k == LogicalKeyboardKey.arrowDown
        ? _sel + 1
        : k == LogicalKeyboardKey.arrowUp
        ? _sel - 1
        : k == LogicalKeyboardKey.pageDown
        ? _sel + page
        : k == LogicalKeyboardKey.pageUp
        ? _sel - page
        : k == LogicalKeyboardKey.home
        ? 0
        : k == LogicalKeyboardKey.end
        ? rows.length - 1
        : null;
    if (to != null) {
      _select(to);
      return KeyEventResult.handled;
    }
    // holding Enter or Ctrl+C must not act repeatedly
    if (e is! KeyDownEvent || !valid) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _open(rows[_sel]);
      return KeyEventResult.handled;
    }
    if (e.physicalKey == PhysicalKeyboardKey.keyE &&
        HardwareKeyboard.instance.isControlPressed) {
      for (final m in widget.menu) {
        if (m.cmd == Cmd.edit && (m.when?.call(rows[_sel]) ?? true)) {
          m.run(rows[_sel]);
          return KeyEventResult.handled;
        }
      }
    }
    if (k == LogicalKeyboardKey.keyC &&
        HardwareKeyboard.instance.isControlPressed) {
      final txt = HardwareKeyboard.instance.isShiftPressed
          ? rows.map(_rowText).join('\n')
          : _rowText(rows[_sel]);
      _copy(txt, 'تم النسخ');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Columns keep a readable width; a narrower window scrolls sideways.
  double get _minWidth => widget.cols.fold(
    0,
    (a, c) =>
        a + (c.width ?? (c.numeric ? 84.0 : math.max(70.0, 36.0 * c.flex))),
  );

  @override
  Widget build(BuildContext context) {
    final h = _rowHeight;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: LayoutBuilder(
          builder: (_, box) {
            final table = Column(
              children: [
                Container(
                  color: C.primary,
                  height: 44,
                  child: Row(
                    children: [
                      for (final c in widget.cols)
                        _cell(c, const {}, head: true),
                    ],
                  ),
                ),
                Expanded(
                  child: widget.rows.isEmpty
                      ? Center(
                          child: Text(
                            bidi(widget.empty),
                            style: const TextStyle(color: C.muted),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          itemExtent: h,
                          itemCount: widget.rows.length,
                          itemBuilder: (_, i) {
                            final r = widget.rows[i];
                            return MouseRegion(
                              onEnter: (_) => setState(() => _hover = i),
                              onExit: (_) => setState(() => _hover = -1),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                // selection shows at once, without waiting to
                                // learn whether a second click follows
                                onTapDown: (_) {
                                  setState(() => _sel = i);
                                  _focus.requestFocus();
                                },
                                onDoubleTap: widget.onOpen == null
                                    ? null
                                    : () => _open(r),
                                onSecondaryTapDown: (d) {
                                  setState(() => _sel = i);
                                  _focus.requestFocus();
                                  _menu(d.globalPosition, r);
                                },
                                child: Container(
                                  color: i == _sel
                                      ? C.secondary.withValues(alpha: .28)
                                      : i == _hover
                                      ? C.secondary.withValues(alpha: .08)
                                      : r['_strong'] == true
                                      ? C.line
                                      : (widget.rowColor?.call(r) ??
                                            (i.isOdd ? C.stripe : C.surface)),
                                  child: r['_line'] != null
                                      ? widget.detail!(r)
                                      : Row(
                                          children: [
                                            for (final c in widget.cols)
                                              _cell(
                                                c,
                                                r,
                                                bold: r['_strong'] == true,
                                              ),
                                          ],
                                        ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                if (widget.footer != null)
                  Container(
                    color: C.line,
                    height: 36,
                    child: Row(
                      children: [
                        for (final c in widget.cols)
                          _cell(c, widget.footer!, bold: true),
                      ],
                    ),
                  ),
              ],
            );
            if (box.maxWidth >= _minWidth) return table;
            return Scrollbar(
              controller: _side,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _side,
                scrollDirection: Axis.horizontal,
                child: SizedBox(width: _minWidth, child: table),
              ),
            );
          },
        ),
      ),
    );
  }
}
