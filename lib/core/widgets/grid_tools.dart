part of 'grid.dart';

/// Headings, menus and the strips above and below a table.
extension _GridTools on _DataGridState {
  Widget _headCell(Col c) {
    final title = _cell(c, const {}, head: true);
    if (!_interactive) return title;
    final sort = _model.sorts.indexWhere((s) => s.key == c.key);
    final filtered = _model.filters.containsKey(c.key);
    final label = Stack(
      children: [
        Positioned.fill(
          child: InkWell(
            onTap: () {
              _model.cycleSort(
                c.key,
                add: HardwareKeyboard.instance.isShiftPressed,
              );
              _changed();
            },
            onSecondaryTapDown: (d) => _headerMenu(d.globalPosition, c),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 18),
              child: title,
            ),
          ),
        ),
        PositionedDirectional(
          end: 6,
          top: 0,
          bottom: 0,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              InkWell(
                onTap: () => _filterColumn(c),
                child: Icon(
                  filtered ? Icons.filter_alt : Icons.filter_alt_outlined,
                  size: 14,
                  color: filtered ? C.secondary : Colors.white38,
                  semanticLabel: 'تصفية ${c.title}',
                ),
              ),
              if (sort >= 0)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_model.sorts.length > 1)
                      Text(
                        '${sort + 1}',
                        style: const TextStyle(fontSize: 9, color: C.secondary),
                      ),
                    Icon(
                      _model.sorts[sort].desc
                          ? Icons.arrow_downward
                          : Icons.arrow_upward,
                      size: 12,
                      color: C.secondary,
                    ),
                  ],
                ),
            ],
          ),
        ),
        // the edge: drag to size, double click to fit
        PositionedDirectional(
          end: 0,
          top: 0,
          bottom: 0,
          width: 5,
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (d) {
                final rtl = Directionality.of(context) == TextDirection.rtl;
                _update(() {
                  _layout.widths = {..._width};
                  _layout.widths[_ids[c]!] =
                      (_width[_ids[c]]! + (rtl ? -d.delta.dx : d.delta.dx))
                          .clamp(40.0, 800.0);
                });
              },
              onHorizontalDragEnd: (_) => _saveLayout(),
              onDoubleTap: () => _autofit(c),
            ),
          ),
        ),
      ],
    );
    // headings are dragged onto each other to reorder
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != _ids[c],
      onAcceptWithDetails: (d) {
        _update(
          () => _layout.move([..._ids.values], d.data, _ids[c]!),
        );
        _saveLayout();
      },
      builder: (_, over, _) => Draggable<String>(
        data: _ids[c]!,
        affinity: Axis.horizontal,
        feedback: Material(
          color: C.primary,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(c.title, style: const TextStyle(color: Colors.white)),
          ),
        ),
        child: ColoredBox(
          color: over.isEmpty ? Colors.transparent : Colors.white24,
          child: SizedBox(height: 44, child: label),
        ),
      ),
    );
  }

  void _autofit(Col c) {
    final extra = viewPrefsOf(context).tableText;
    final painter = TextPainter(textDirection: TextDirection.rtl);
    double measure(String t, double size) {
      painter.text = TextSpan(
        text: t,
        style: TextStyle(fontFamily: 'Cairo', fontSize: size + extra),
      );
      painter.layout();
      return painter.width;
    }

    var w = measure(c.title, 12) + 30;
    for (final r in _rows.take(500)) {
      if (r['_line'] == null) w = math.max(w, measure(c.text(r), 13) + 22);
    }
    painter.dispose();
    _update(() {
      _layout.widths = {..._width, _ids[c]!: w.clamp(40.0, 800.0)};
    });
    _saveLayout();
  }

  Future<void> _filterColumn(Col c) async {
    final column = _columns[c.key]!;
    final values = <String, String>{};
    if (column.kind == ColKind.status || column.kind == ColKind.text) {
      for (final r in _host == null ? widget.rows : await _all()) {
        final raw = _host == null ? _value(r, c.key) : r[c.key];
        final key = '${raw ?? ''}';
        values.putIfAbsent(key, () {
          try {
            return c.text(r);
          } catch (_) {
            return key;
          }
        });
        if (values.length > 500) break;
      }
    }
    if (!mounted) return;
    final chosen = await showColumnFilter(
      context,
      title: c.title,
      kind: column.kind,
      current: _model.filters[c.key],
      values: values,
    );
    if (chosen == null || !mounted) return;
    final f = chosen.filter;
    f == null ? _model.filters.remove(c.key) : _model.filters[c.key] = f;
    _changed();
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) {
    final ink = Act.ofIcon(icon)?.ink;
    return PopupMenuItem(
      value: value,
      height: 36,
      child: Row(
        children: [
          Icon(icon, size: 18, color: ink),
          const SizedBox(width: 8),
          Text(label, style: ink == null ? null : TextStyle(color: ink)),
        ],
      ),
    );
  }

  RelativeRect _at(Offset pos) {
    final area = Overlay.of(context).context.findRenderObject()! as RenderBox;
    // inside the window, whichever edge the click is near
    return RelativeRect.fromRect(
      area.globalToLocal(pos) & Size.zero,
      Offset.zero & area.size,
    );
  }

  Future<void> _headerMenu(Offset pos, Col c) async {
    final at = _cols.indexOf(c);
    final v = await showMenu<String>(
      context: context,
      position: _at(pos),
      items: [
        _item('filter', Icons.filter_alt_outlined, 'تصفية'),
        _item('fit', Icons.fit_screen_outlined, 'ملاءمة عرض العمود'),
        _item('pin', Icons.push_pin_outlined, 'تثبيت حتى هذا العمود'),
        if (_layout.pinned > 0)
          _item('unpin', Icons.push_pin, 'إلغاء التثبيت'),
        _item('hide', Icons.visibility_off_outlined, 'إخفاء العمود'),
        _item('columns', Icons.view_column_outlined, 'الأعمدة الظاهرة…'),
      ],
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'filter':
        await _filterColumn(c);
      case 'fit':
        _autofit(c);
      case 'columns':
        await _chooseColumns();
      default:
        _update(() {
          if (v == 'pin') _layout.pinned = at + 1;
          if (v == 'unpin') _layout.pinned = 0;
          if (v == 'hide' && _cols.length > 1) _layout.hidden.add(_ids[c]!);
        });
        _saveLayout();
    }
  }

  Future<void> _chooseColumns() async {
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, set) {
          void both(VoidCallback f) {
            set(f);
            _update(() {});
          }

          return AlertDialog(
            title: const Text('الأعمدة الظاهرة'),
            content: SizedBox(
              width: 300,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final c in widget.cols)
                      CheckboxListTile(
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(c.title),
                        value: !_layout.hidden.contains(_ids[c]),
                        onChanged: (v) => both(
                          () => v!
                              ? _layout.hidden.remove(_ids[c])
                              : _layout.hidden.add(_ids[c]!),
                        ),
                      ),
                    const Divider(),
                    CheckboxListTile(
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('ترقيم الصفوف'),
                      value: _layout.numbers,
                      onChanged: (v) => both(() => _layout.numbers = v!),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => both(() {
                  _layout = GridLayout()
                    ..saved = _layout.saved
                    ..opening = _layout.opening;
                }),
                child: const Text('الوضع الافتراضي'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('تم'),
              ),
            ],
          );
        },
      ),
    );
    _saveLayout();
  }

  void _menu(Offset pos, DRow r) {
    final acts = widget.menu.where((m) => m.when?.call(r) ?? true).toList();
    final cell = _cellText, many = _selected;
    showMenu<String>(
      context: context,
      position: _at(pos),
      items: [
        if (widget.onOpen != null) _item('open', Icons.open_in_new, 'فتح'),
        for (var i = 0; i < acts.length; i++)
          _item('$i', acts[i].icon ?? Icons.chevron_left, acts[i].label),
        if (cell != null && cell.isNotEmpty)
          _item('cell', Icons.content_copy_outlined, 'نسخ الخلية'),
        _item('row', Icons.copy, 'نسخ السطر'),
        if (many.length > 1)
          _item('rows', Icons.copy_all, 'نسخ ${many.length} أسطر إلى Excel'),
      ],
    ).then((v) {
      if (v == null || !mounted) return;
      switch (v) {
        case 'open':
          _open(r);
        case 'cell':
          _copy(cell!, 'تم نسخ الخلية');
        case 'row':
          _copy(_rowText(r), 'تم نسخ السطر');
        case 'rows':
          _copy(_sheet(many), 'تم النسخ');
        default:
          acts[int.parse(v)].run(r);
      }
    });
  }

  void _clear() {
    _model.filters.clear();
    _model.search = '';
    _find.clear();
    _changed();
  }

  Widget _filterBar() => Padding(
    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
    child: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_searching)
          SizedBox(
            width: 230,
            child: TextField(
              controller: _find,
              focusNode: _findFocus,
              onChanged: (v) {
                _model.search = v;
                _changed();
              },
              decoration: InputDecoration(
                hintText: 'بحث داخل الجدول',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: IconButton(color: Act.close.ink, 
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: 'إغلاق البحث',
                  onPressed: () {
                    _searching = false;
                    _model.search = '';
                    _find.clear();
                    _changed();
                  },
                ),
              ),
            ),
          ),
        for (final f in _model.filters.entries)
          InputChip(
            label: Text(
              bidi(
                f.value.describe(
                  widget.cols
                          .where((c) => c.key == f.key)
                          .map((c) => c.title)
                          .firstOrNull ??
                      f.key,
                ),
              ),
            ),
            onDeleted: () {
              _model.filters.remove(f.key);
              _changed();
            },
          ),
        if (_model.filtering)
          TextButton(onPressed: _clear, child: const Text('مسح الفلاتر')),
      ],
    ),
  );

  /// Columns whose values add up: not prices, averages or running balances.
  static final _noSum = RegExp(r'سعر|رصيد|متوسط|%|الحد|#|رقم|متوقع|متوفر');

  /// Sums of [rows] per column, each currency (or unit) on its own.
  String _sums(List<DRow> rows) {
    final out = <String>[];
    final curColumn = widget.cols.where((c) => c.title == 'العملة').firstOrNull;
    for (final c in _cols.where((c) => c.numeric && !_noSum.hasMatch(c.title))) {
      final sums = <String, int>{};
      var readable = true;
      for (final r in rows) {
        if (!_DataGridState._record(r)) continue;
        final raw = r[c.key];
        final int? v = raw is int
            ? (c.type == CT.int_ ? raw * Fx.mScale : raw)
            : (raw == null || raw == '' ? 0 : shownNumber('$raw'));
        if (v == null) {
          readable = false;
          break;
        }
        // metres and tons are never added together
        final of = c.type == CT.qty
            ? '${r['unit'] ?? r['uname'] ?? ''}'
            : '${c.curKey != null ? r[c.curKey] : (curColumn != null ? r[curColumn.key] : r['cur']) ?? ''}';
        sums[of] = (sums[of] ?? 0) + v;
      }
      if (!readable || sums.isEmpty) continue;
      out.add(
        '${c.title}: ${sums.entries.map((e) => '${c.type == CT.qty ? Fx.qty(e.value) : fmtMoney(e.value, e.key.isEmpty ? null : e.key)} ${e.key}'.trim()).join(' | ')}',
      );
    }
    return out.join('   •   ');
  }

  Widget _statusBar() {
    final picked = _many.isEmpty ? const <DRow>[] : _selected;
    final records = _rows.where(_DataGridState._record).length;
    Widget tool(IconData icon, String tip, VoidCallback onTap) => IconButton(
      icon: Icon(icon, size: 16, color: C.muted),
      tooltip: tip,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 24),
      onPressed: onTap,
    );
    const style = TextStyle(fontSize: 11.5, color: C.muted);
    final count = picked.isNotEmpty
        ? 'المحدد: ${picked.length}   •   ${_sums(picked)}'
        : null;
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: C.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: count != null || !_model.filtering
                ? Text(
                    bidi(count ?? '$records سجل'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  )
                : FutureBuilder<List<DRow>>(
                    future: _all(),
                    builder: (_, snap) {
                      final all = snap.data;
                      if (all == null) return const SizedBox();
                      final sums = _sums(all);
                      return Text(
                        bidi(
                          'النتائج: ${all.where(_DataGridState._record).length}'
                          '${sums.isEmpty ? '' : '   •   $sums'}',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style.copyWith(
                          color: C.text,
                          fontWeight: FontWeight.w700,
                        ),
                      );
                    },
                  ),
          ),
          tool(Icons.search, 'بحث داخل الجدول (Ctrl+Alt+F)', _openSearch),
          PopupMenuButton<String>(
            tooltip: 'الفلاتر المحفوظة',
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.bookmarks_outlined, size: 16, color: C.muted),
            onSelected: _saved,
            itemBuilder: (_) => [
              for (final n in _layout.saved.keys)
                _item(
                  '+$n',
                  _layout.opening == n ? Icons.star : Icons.filter_list,
                  n,
                ),
              if (_model.active) _item('save', Icons.save_outlined, 'احفظ الحالي باسم…'),
              for (final n in _layout.saved.keys) ...[
                _item('*$n', Icons.star_outline, 'اجعل «$n» الافتراضي'),
                _item('-$n', Icons.delete_outline, 'حذف «$n»'),
              ],
              if (_layout.saved.isEmpty && !_model.active)
                const PopupMenuItem(
                  enabled: false,
                  child: Text('رتّب أو صفِّ ثم احفظ'),
                ),
            ],
          ),
          tool(Icons.view_column_outlined, 'الأعمدة الظاهرة', _chooseColumns),
        ],
      ),
    );
  }

  Future<void> _saved(String v) async {
    final name = v.substring(1);
    if (v.startsWith('+')) {
      GridLayout.restore(_model, _layout.saved[name]!);
      _find.text = _model.search;
      _searching = _model.search.isNotEmpty;
      _changed();
      return;
    }
    if (v == 'save') {
      final input = TextEditingController();
      final chosen = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('اسم الفلتر'),
          content: TextField(
            controller: input,
            autofocus: true,
            onSubmitted: (t) => Navigator.pop(d, t),
          ),
          actions: [
            FilledButton(style: Act.save.filled, 
              onPressed: () => Navigator.pop(d, input.text),
              child: const Text('حفظ'),
            ),
          ],
        ),
      );
      if (chosen == null || chosen.trim().isEmpty || !mounted) return;
      _update(
        () => _layout.saved[chosen.trim()] = GridLayout.snapshot(_model),
      );
    } else if (v.startsWith('*')) {
      _update(() => _layout.opening = name);
    } else {
      _update(() {
        _layout.saved.remove(name);
        if (_layout.opening == name) _layout.opening = null;
      });
    }
    _saveLayout();
  }
}
