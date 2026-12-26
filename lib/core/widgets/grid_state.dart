part of 'grid.dart';

const _numberColumn = 44.0;

class _DataGridState extends State<DataGrid> {
  /// The current row (keyboard) and the other selected ones, as indexes of
  /// [_rows].
  int _sel = -1;
  int _anchor = -1;
  final _many = <int>{};
  int _hover = -1;
  final _focus = FocusNode();
  final _findFocus = FocusNode();
  final _scroll = ScrollController();
  final _side = ScrollController();
  late final _find = TextEditingController();
  bool _searching = false;

  GridLayout _layout = GridLayout();
  GridHost? _host;
  late GridModel _model;
  List<DRow> _rows = const [];
  List<Col> _cols = const [];
  Map<String, double> _width = const {};

  /// What the layout knows each column by: two columns may read one field.
  Map<Col, String> _ids = const {};

  /// The cell the pointer last pressed, for "copy cell".
  String? _cellText;

  /// All matching records of a paged list, fetched once per change.
  Future<List<DRow>>? _everything;

  void _update(VoidCallback f) => setState(f);

  String get _table => widget.cols.map((c) => '${c.key}:${c.title}').join('|');

  /// A ledger or a list with sub-lines keeps its own order: moving rows would
  /// make a running balance or a line's parent wrong.
  bool get _ledger => widget.rows.any(
    (r) => r['_line'] != null || (r['_strong'] == true && r['_fixed'] == null),
  );

  /// An opening line or a subtotal: it holds its place and is not a record.
  static bool _record(DRow r) =>
      r['_line'] == null && r['_sub'] == null && r['_fixed'] == null;
  bool get _interactive => _host != null || !_ledger;

  double get _rowHeight {
    final v = viewPrefsOf(context);
    return v.density.row - (widget.dense ? 6 : 0) + v.tableText * 1.5;
  }

  @override
  void initState() {
    super.initState();
    _loadLayout();
  }

  Future<void> _loadLayout() async {
    final load = GridStore.load;
    if (load == null) return;
    final layout = GridLayout.decode(await load(_table));
    if (!mounted) return;
    setState(() {
      _layout = layout;
      final opening = layout.saved[layout.opening];
      if (opening != null && !_model.active) {
        GridLayout.restore(_model, opening);
        _changed();
      }
    });
  }

  void _saveLayout() => GridStore.save?.call(_table, _layout.encode());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _host = GridHost.of(context);
    _model =
        _host?.model ?? GridStore.session.putIfAbsent(_table, GridModel.new);
    _find.text = _model.search;
    final host = _host;
    if (host != null && !host.ready && _model.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) host.changed(_columns);
      });
    }
    _searching = _searching || _model.search.isNotEmpty;
  }

  @override
  void dispose() {
    _focus.dispose();
    _findFocus.dispose();
    _find.dispose();
    _scroll.dispose();
    _side.dispose();
    super.dispose();
  }

  /// What identifies a record across searches, filters and reloads.
  static Object _id(DRow r) => r['id'] == null && r['source_id'] == null
      ? r.values.join('|')
      : '${r['source_type']}|${r['source_id']}|${r['id']}|${r['_line']}';

  @override
  void didUpdateWidget(DataGrid old) {
    super.didUpdateWidget(old);
    _hover = -1;
    _everything = null;
    final was = _rows;
    _rows = _view();
    _keepSelection(was);
  }

  void _keepSelection(List<DRow> old) {
    _many.clear();
    _anchor = -1;
    if (_sel < 0 || _sel >= old.length) {
      _sel = -1;
      return;
    }
    // the same record; if it was removed, its nearest surviving neighbour; a
    // list with none of them (another search) selects nothing
    final at = <Object, int>{
      for (var i = 0; i < _rows.length; i++) _id(_rows[i]): i,
    };
    final was = _sel;
    _sel = -1;
    for (var d = 0; d < old.length && _sel < 0; d++) {
      for (final j in [was + d, was - d]) {
        if (j >= 0 && j < old.length && at[_id(old[j])] != null) {
          _sel = at[_id(old[j])]!;
          break;
        }
      }
    }
  }

  // ----- what is shown -----

  ColKind _kind(Col c) {
    if (c.type == CT.status) return ColKind.status;
    if (c.numeric) return ColKind.number;
    if (c.title.contains('تاريخ') || c.key.contains('date')) {
      return ColKind.date;
    }
    return ColKind.text;
  }

  Map<String, GridColumn> get _columns {
    final has = widget.rows.isEmpty ? const <String>{} : widget.rows.first.keys;
    final byYear = has.contains('fiscal_year');
    return {
      for (final c in widget.cols)
        c.key: (
          kind: _kind(c),
          // stored counts are whole numbers; amounts and quantities are 1e4
          scale: c.type == CT.int_ ? Fx.mScale : 1,
          sortBy: c.key == 'number' && byYear
              ? ['fiscal_year', 'number']
              : [c.key],
        ),
    };
  }

  /// What sorting and filtering read in memory: the stored value, except for
  /// words the column makes up itself.
  Object? _value(DRow r, String key) {
    for (final c in widget.cols) {
      if (c.key != key) continue;
      return c.fmt != null && !c.numeric && c.type != CT.status
          ? c.text(r)
          : r[key];
    }
    return r[key];
  }

  String _searchText(DRow r) =>
      [for (final c in widget.cols) c.text(r)].join(' ');

  List<DRow> _view() {
    if (_host != null || !_interactive || !_model.active) return widget.rows;
    final body = [
      for (final r in widget.rows)
        if (r['_fixed'] == null) r,
    ];
    return [
      for (final r in widget.rows)
        if (r['_fixed'] == 'top') r,
      ..._model.apply(body, _value, _columns, _searchText),
      // a subtotal is of everything: not of a filtered view
      if (!_model.filtering)
        for (final r in widget.rows)
          if (r['_fixed'] == 'bottom') r,
    ];
  }

  DRow? _footer() {
    final given = widget.footer;
    if (given == null || !(_model.filtering && _interactive)) return given;
    // a paged list only holds one page: no sum of it is the sum of the match
    if (_host != null) return null;
    return filteredTotals(widget.cols, given, [
      for (final r in _rows)
        if (_record(r)) r,
    ]);
  }

  /// Sorting or filtering changed.
  void _changed() {
    final was = _rows;
    _everything = null;
    _rows = _view();
    _keepSelection(was);
    _host?.changed(_columns);
    setState(() {});
  }

  Future<List<DRow>> _all() =>
      _everything ??= _host?.all() ?? Future.value(_rows);

  // ----- selection and keys -----

  List<DRow> get _selected {
    final at = {..._many, if (_sel >= 0) _sel}.toList()..sort();
    return [
      for (final i in at)
        if (i < _rows.length) _rows[i],
    ];
  }

  void _pick(int i) {
    final keys = HardwareKeyboard.instance;
    setState(() {
      if (keys.isShiftPressed && _sel >= 0) {
        final from = _anchor < 0 ? _sel : _anchor;
        _anchor = from;
        _many
          ..clear()
          ..addAll([
            for (var k = math.min(from, i); k <= math.max(from, i); k++) k,
          ]);
      } else if (keys.isControlPressed) {
        if (_sel >= 0) _many.add(_sel);
        _many.contains(i) && i != _sel ? _many.remove(i) : _many.add(i);
        _anchor = -1;
      } else {
        _many.clear();
        _anchor = -1;
      }
      _sel = i;
    });
    _focus.requestFocus();
  }

  void _select(int i) {
    if (_rows.isEmpty) return;
    setState(() {
      final to = i.clamp(0, _rows.length - 1);
      if (HardwareKeyboard.instance.isShiftPressed && _sel >= 0) {
        if (_anchor < 0) _anchor = _sel;
        _many
          ..clear()
          ..addAll([
            for (var k = math.min(_anchor, to); k <= math.max(_anchor, to); k++)
              k,
          ]);
      } else {
        _many.clear();
        _anchor = -1;
      }
      _sel = to;
    });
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
      : _cols.map((c) => c.text(r)).join('\t');

  /// Rows as a spreadsheet takes them, with the headings when more than one.
  String _sheet(List<DRow> rows) => [
    if (rows.length > 1) _cols.map((c) => c.title).join('\t'),
    ...rows.map(_rowText),
  ].join('\n');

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

  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
    });
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final rows = _rows, k = e.logicalKey;
    final control = HardwareKeyboard.instance.isControlPressed;
    if (control &&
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
    if (to != null && !_findFocus.hasFocus) {
      _select(to);
      return KeyEventResult.handled;
    }
    // holding Enter or Ctrl+C must not act repeatedly
    if (e is! KeyDownEvent || _findFocus.hasFocus)
      return KeyEventResult.ignored;
    if (control && e.physicalKey == PhysicalKeyboardKey.keyA) {
      setState(() {
        _many.addAll([for (var i = 0; i < rows.length; i++) i]);
        if (_sel < 0 && rows.isNotEmpty) _sel = 0;
      });
      return KeyEventResult.handled;
    }
    if (!valid) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _open(rows[_sel]);
      return KeyEventResult.handled;
    }
    if (e.physicalKey == PhysicalKeyboardKey.keyE && control) {
      for (final m in widget.menu) {
        if (m.cmd == Cmd.edit && (m.when?.call(rows[_sel]) ?? true)) {
          m.run(rows[_sel]);
          return KeyEventResult.handled;
        }
      }
    }
    if (k == LogicalKeyboardKey.keyC && control) {
      final txt = HardwareKeyboard.instance.isShiftPressed
          ? _sheet(rows)
          : _sheet(_selected);
      _copy(txt, 'تم النسخ');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final layout = _layout;
    final byId = <String, Col>{};
    for (final c in widget.cols) {
      var id = c.key;
      for (var n = 2; byId.containsKey(id); n++) {
        id = '${c.key}#$n';
      }
      byId[id] = c;
    }
    _ids = {for (final e in byId.entries) e.value: e.key};
    _cols = [
      for (final k in layout.visible([...byId.keys])) byId[k]!,
    ];
    _rows = _view();
    widget.controller?._view = () =>
        (cols: _cols, rows: _rows, filtering: _interactive && _model.filtering);
    final h = _rowHeight;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: CallbackShortcuts(
        bindings: {
          if (_interactive)
            const SingleActivator(
              LogicalKeyboardKey.keyF,
              control: true,
              alt: true,
            ): _openSearch,
        },
        child: Focus(
          focusNode: _focus,
          onKeyEvent: _key,
          child: Column(
            children: [
              if (_searching || _model.filters.isNotEmpty) _filterBar(),
              Expanded(
                child: LayoutBuilder(builder: (_, box) => _table_(box, h)),
              ),
              if (_interactive)
                LayoutBuilder(
                  // a very narrow table has no room for the tools
                  builder: (_, b) =>
                      b.maxWidth < 320 ? const SizedBox() : _statusBar(),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Column widths: what the user set, else the column's share of the room,
  /// never below a readable width.
  Map<String, double> _widths(double room) {
    double least(Col c) =>
        c.width ?? (c.numeric ? 84.0 : math.max(70.0, 36.0 * c.flex));
    final out = <String, double>{};
    var left = room, shares = 0;
    for (final c in _cols) {
      final set = _layout.widths[_ids[c]] ?? c.width;
      if (set != null) {
        out[_ids[c]!] = set;
        left -= set;
      } else {
        shares += c.flex;
      }
    }
    for (final c in _cols) {
      out[_ids[c]!] ??= math.max(least(c), left * c.flex / shares);
    }
    return out;
  }

  Widget _table_(BoxConstraints box, double h) {
    final numbers = _layout.numbers ? _numberColumn : 0.0;
    _width = _widths(box.maxWidth - numbers);
    final total = numbers + _width.values.fold(0.0, (a, b) => a + b);
    final wide = total > box.maxWidth + 1;
    final width = wide ? total : box.maxWidth;
    final table = Column(
      children: [
        Container(
          color: C.primary,
          height: 44,
          child: _strip(
            (c) => _headCell(c),
            background: C.primary,
            number: _cell(const Col('#', '#'), const {}, head: true),
          ),
        ),
        Expanded(
          child: _rows.isEmpty
              ? Center(
                  child: Text(
                    bidi(
                      _model.filtering
                          ? 'لا نتائج مع هذه الفلاتر'
                          : widget.empty,
                    ),
                    style: const TextStyle(color: C.muted),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  itemExtent: h,
                  itemCount: _rows.length,
                  itemBuilder: (_, i) => _row(i),
                ),
        ),
        // a total given by the screen is of everything: a filtered view shows
        // its own, of the same columns
        if (_footer() case final footer?)
          Container(
            color: C.line,
            height: 36,
            child: _strip(
              (c) => _cell(c, footer, bold: true),
              background: C.line,
            ),
          ),
      ],
    );
    if (!wide) return table;
    return Scrollbar(
      controller: _side,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _side,
        scrollDirection: Axis.horizontal,
        child: SizedBox(width: width, child: table),
      ),
    );
  }

  /// One line of cells. Pinned columns are drawn again on top, moved by what
  /// the table has scrolled, so they stay where they were.
  Widget _strip(
    Widget Function(Col c) cell, {
    required Color background,
    Widget? number,
  }) {
    Widget sized(Col c) => SizedBox(width: _width[_ids[c]], child: cell(c));
    final gutter = !_layout.numbers
        ? null
        : SizedBox(width: _numberColumn, child: number ?? const SizedBox());
    final row = Row(children: [?gutter, for (final c in _cols) sized(c)]);
    final pinned = math.min(_layout.pinned, _cols.length);
    if (pinned == 0) return row;
    return Stack(
      children: [
        row,
        AnimatedBuilder(
          animation: _side,
          builder: (_, child) => PositionedDirectional(
            start: _side.hasClients ? _side.offset : 0,
            top: 0,
            bottom: 0,
            child: child!,
          ),
          child: ColoredBox(
            color: background,
            child: Row(
              children: [?gutter, for (final c in _cols.take(pinned)) sized(c)],
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(int i) {
    final r = _rows[i];
    final base = r['_strong'] == true
        ? C.line
        : (widget.rowColor?.call(r) ?? (i.isOdd ? C.stripe : C.surface));
    final color = i == _sel || _many.contains(i)
        ? Color.alphaBlend(C.secondary.withValues(alpha: .28), C.surface)
        : i == _hover
        ? Color.alphaBlend(C.secondary.withValues(alpha: .08), C.surface)
        : base;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = i),
      onExit: (_) => setState(() => _hover = -1),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // selection shows at once, without waiting to learn whether a second
        // click follows
        onTapDown: (_) => _pick(i),
        onDoubleTap: widget.onOpen == null ? null : () => _open(r),
        onSecondaryTapDown: (d) {
          if (!_many.contains(i)) _many.clear();
          setState(() => _sel = i);
          _focus.requestFocus();
          _menu(d.globalPosition, r);
        },
        child: ColoredBox(
          color: color,
          child: r['_line'] != null
              ? widget.detail!(r)
              : _strip(
                  (c) => Listener(
                    onPointerDown: (_) => _cellText = c.text(r),
                    child: _cell(c, r, bold: r['_strong'] == true),
                  ),
                  background: color,
                  number: Center(
                    child: Text(
                      // records are counted, not the lines under them
                      _record(r)
                          ? '${_rows.take(i + 1).where(_record).length}'
                          : '',
                      style: const TextStyle(fontSize: 11, color: C.muted),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _cell(Col c, DRow r, {bool head = false, bool bold = false}) {
    final t = head ? c.title : c.text(r);
    final extra = viewPrefsOf(context).tableText.toDouble();
    final ink = head ? null : moneyInk(c.title, t);
    final style = TextStyle(
      fontSize: (head ? 12 : 13) + extra,
      height: head ? 1.25 : null,
      fontWeight: head || bold ? FontWeight.w700 : FontWeight.w400,
      color: head
          ? Colors.white
          : ink != null
          ? Color(0xFF000000 | ink)
          : ((c.type == CT.status && r[c.key] == 'cancelled') ||
                    (c.numeric && t.trimLeft().startsWith('-'))
                ? C.danger
                : widget.textColor?.call(r) ?? C.text),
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
    if (!head && c.type == CT.status && c.fmt == null && t.isNotEmpty) {
      w = StatusBadge('${r[c.key]}', size: style.fontSize! - 1);
    }
    final padded = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Align(
        alignment: c.numeric
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: head
            ? w
            : Tooltip(
                message: t,
                waitDuration: const Duration(milliseconds: 600),
                child: w,
              ),
      ),
    );
    if (!widget.ruled) return padded;
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: BorderDirectional(start: BorderSide(color: C.line)),
      ),
      position: DecorationPosition.foreground,
      child: SizedBox(height: double.infinity, child: padded),
    );
  }
}
