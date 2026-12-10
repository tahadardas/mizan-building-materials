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
  const MenuAct(this.label, this.run, {this.icon, this.when});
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
    this.copyModule,
    this.copyNeeds = const {},
  });
  final Color? Function(DRow r)? rowColor;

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
  final _focus = FocusNode();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _rowText(DRow r) => widget.cols.map((c) => c.text(r)).join('\t');

  Widget _cell(Col c, DRow r, {bool head = false, bool bold = false}) {
    final t = head ? c.title : c.text(r);
    final style = TextStyle(
      fontSize: 13,
      fontWeight: head || bold ? FontWeight.w700 : FontWeight.w400,
      color: head
          ? Colors.white
          : ((c.type == CT.status && r[c.key] == 'cancelled') ||
                    (c.numeric && t.trimLeft().startsWith('-'))
                ? C.danger
                : C.text),
    );
    Widget w = Text(
      t,
      style: style,
      overflow: TextOverflow.ellipsis,
      maxLines: 1,
    );
    if (c.numeric && !head)
      w = Directionality(textDirection: TextDirection.ltr, child: w);
    final align = c.numeric
        ? AlignmentDirectional.centerEnd
        : AlignmentDirectional.centerStart;
    final box = Padding(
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
    return c.width != null
        ? SizedBox(width: c.width, child: box)
        : Expanded(flex: c.flex, child: box);
  }

  void _menu(Offset pos, DRow r) {
    final acts = widget.menu.where((m) => m.when?.call(r) ?? true).toList();
    final items = <PopupMenuEntry<int>>[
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
    showMenu<int>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: items,
    ).then((v) {
      if (v == null) return;
      if (v == -1) {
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
      await DataGrid.copyAuthorizer?.call(widget.copyModule, widget.copyNeeds);
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: txt));
    if (mounted) toast(context, done);
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final rows = widget.rows;
    if (e.logicalKey == LogicalKeyboardKey.arrowDown &&
        _sel < rows.length - 1) {
      setState(() => _sel++);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp && _sel > 0) {
      setState(() => _sel--);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter &&
        _sel >= 0 &&
        _sel < rows.length) {
      widget.onOpen?.call(rows[_sel]);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.keyC &&
        HardwareKeyboard.instance.isControlPressed &&
        _sel >= 0 &&
        _sel < rows.length) {
      final txt = HardwareKeyboard.instance.isShiftPressed
          ? rows.map(_rowText).join('\n')
          : _rowText(rows[_sel]);
      _copy(txt, 'تم النسخ');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.dense ? 30.0 : 36.0;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: Column(
          children: [
            Container(
              color: C.primary,
              height: 38,
              child: Row(
                children: [
                  for (final c in widget.cols) _cell(c, const {}, head: true),
                ],
              ),
            ),
            Expanded(
              child: widget.rows.isEmpty
                  ? Center(
                      child: Text(
                        widget.empty,
                        style: const TextStyle(color: C.muted),
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      itemExtent: h,
                      itemCount: widget.rows.length,
                      itemBuilder: (_, i) {
                        final r = widget.rows[i];
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            setState(() => _sel = i);
                            _focus.requestFocus();
                          },
                          onDoubleTap: widget.onOpen == null
                              ? null
                              : () => widget.onOpen!(r),
                          onSecondaryTapDown: (d) {
                            setState(() => _sel = i);
                            _menu(d.globalPosition, r);
                          },
                          child: Container(
                            color: i == _sel
                                ? C.secondary.withValues(alpha: .18)
                                : (widget.rowColor?.call(r) ??
                                      (i.isOdd ? C.stripe : C.surface)),
                            child: Row(
                              children: [
                                for (final c in widget.cols) _cell(c, r),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (widget.footer != null)
              Container(
                color: const Color(0xFFE2E8F0),
                height: 36,
                child: Row(
                  children: [
                    for (final c in widget.cols)
                      _cell(c, widget.footer!, bold: true),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
