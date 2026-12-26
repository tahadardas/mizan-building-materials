part of 'invoice_dialog.dart';

/// The materials of the invoice, one row each.
extension _Lines on _S {
  static const _numW = 26.0,
      _unitW = 132.0,
      _fieldW = 110.0,
      _stockW = 88.0,
      _delW = 36.0;

  Widget _linesTable() {
    final stock = !isReturn;
    Widget head(String t, double w, {String? tip}) => SizedBox(
      width: w,
      child: _tipped(
        tip,
        Text(
          t,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
      ),
    );
    final table = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: C.primary,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              head('#', _numW),
              const Expanded(
                child: Text(
                  'المادة',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              gap(6),
              head('الوحدة', _unitW),
              gap(6),
              head('الكمية', _fieldW),
              gap(6),
              head('السعر', _fieldW),
              gap(6),
              head('الإجمالي', _fieldW),
              if (stock) ...[
                head('المتوفر', _stockW, tip: 'الرصيد قبل هذه الفاتورة'),
                head('المتوقع', _stockW, tip: 'الرصيد بعد حفظ هذه الفاتورة'),
              ],
              const SizedBox(width: _delW),
            ],
          ),
        ),
        Expanded(
          child: Builder(
            builder: (context) => Theme(
              data: Theme.of(context).copyWith(
                inputDecorationTheme: Theme.of(context).inputDecorationTheme
                    .copyWith(
                      floatingLabelBehavior: FloatingLabelBehavior.never,
                      filled: true,
                      fillColor: C.surface,
                    ),
              ),
              child: ListView(
                controller: _linesScroll,
                padding: const EdgeInsets.all(8),
                children: [
                  for (var i = 0; i < lines.length; i++) _lineRow(i),
                  if (!isReturn)
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          style: Act.add.quiet,
                          onPressed: _addLine,
                          icon: const Icon(Icons.add),
                          label: const Text('إضافة بند (Insert)'),
                        ),
                        Tooltip(
                          message:
                              'المادة، الوحدة (اختياري)، الكمية، السعر (اختياري) — Ctrl+Shift+V',
                          child: TextButton.icon(
                            onPressed: _pasteLines,
                            icon: const Icon(Icons.content_paste_go_outlined),
                            label: const Text('لصق من Excel'),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ColoredBox(
        color: C.bg,
        child: LayoutBuilder(
          builder: (_, box) {
            // a narrow window scrolls sideways instead of crushing columns
            const min = 900.0;
            if (box.maxWidth >= min) return table;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: min, child: table),
            );
          },
        ),
      ),
    );
  }

  /// A title-row action: with its words when there is room, an icon with a
  /// tooltip on a narrow window, so the title is never cut.
  Widget _barButton(String label, IconData icon, VoidCallback? onPressed) =>
      MediaQuery.sizeOf(context).width < 1400
      ? IconButton(
          tooltip: label,
          onPressed: onPressed,
          icon: Icon(icon, size: 20),
        )
      : TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
        );

  Widget _status() {
    final (label, color) = widget.correct
        ? ('مرحّلة', C.success)
        : ('مسودة', C.accent);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  static Widget _tipped(String? tip, Widget child) =>
      tip == null ? child : Tooltip(message: tip, child: child);

  Widget _stockCell(int? v, {bool warn = false}) => SizedBox(
    width: _stockW,
    child: Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        v == null ? '' : bidi(Fx.qty(v)),
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: warn ? C.danger : C.muted,
          fontWeight: warn ? FontWeight.w800 : null,
        ),
      ),
    ),
  );

  Widget _lineRow(int i) {
    final l = lines[i];
    final pname =
        products.where((p) => p.id == l.productId).firstOrNull?.label ?? '';
    return _LineMark(
      i,
      key: ObjectKey(l),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: _numW,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('${i + 1}'),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: isReturn
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(pname),
                        )
                      : Picker(
                          label: 'المادة',
                          options: products,
                          value: l.productId,
                          autofocus: i == 0 && lines.length == 1,
                          focusNode: l.focus,
                          onChanged: (o) {
                            _onProduct(l, o);
                            if (o == null) return;
                            // the quantity comes next; after the picker's own
                            // move the keyboard would land further on
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (mounted) l.qtyFocus.requestFocus();
                            });
                          },
                        ),
                ),
                gap(6),
                SizedBox(
                  width: _unitW,
                  child: isReturn
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(l.units.firstOrNull?.label ?? ''),
                        )
                      : DD(
                          label: 'الوحدة',
                          options: l.units,
                          value: l.unitId,
                          onChanged: (v) async {
                            l.unitId = v as int?;
                            l.gen++;
                            l.newPrice();
                            l.price.clear();
                            await _refreshPrice(l);
                            _update(() {});
                          },
                        ),
                ),
                gap(6),
                SizedBox(
                  width: _fieldW,
                  child: _arrows(
                    i,
                    (x) => x.qtyFocus,
                    TF(
                      l.qty,
                      isReturn
                          ? 'الكمية (≤${Fx.qty(l.maxQty ?? 0)})'
                          : 'الكمية',
                      num: true,
                      focusNode: l.qtyFocus,
                      onChanged: (_) {
                        _refigure();
                        _previewReturn(l);
                      },
                    ),
                  ),
                ),
                gap(6),
                SizedBox(
                  width: _fieldW,
                  child: _arrows(
                    i,
                    (x) => x.priceFocus,
                    _figured(
                      () => TF(
                        l.price,
                        'السعر',
                        error:
                            l.productId != null && l.price.text.trim().isEmpty
                            ? 'السعر غير محدد'
                            : _belowCost(l)
                            ? 'أقل من التكلفة'
                            : null,
                        num: true,
                        focusNode: l.priceFocus,
                        readOnly: isReturn,
                        // which price this is; a press takes the listed one
                        suffix: !isSale || isReturn || l.price.text.isEmpty
                            ? null
                            : Tooltip(
                                message: 'إعادة تسعير هذا البند من الدليل',
                                child: InkWell(
                                  canRequestFocus: false,
                                  onTap: () async {
                                    l.newPrice();
                                    await _refreshPrice(l);
                                    _refigure();
                                  },
                                  child: Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: 6,
                                    ),
                                    child: Text(
                                      l.manualPrice
                                          ? 'يدوي'
                                          : l.source == 'wholesale'
                                          ? 'جملة'
                                          : l.source == 'retail'
                                          ? 'مفرق'
                                          : 'محفوظ',
                                      style: const TextStyle(
                                        color: C.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                        onChanged: (_) {
                          l.manualPrice = true;
                          _refigure();
                        },
                        // Enter on a complete line goes to the next line's product
                        onSubmit: () {
                          if (isReturn) {
                            FocusScope.of(context).nextFocus();
                          } else if (l.productId == null) {
                            l.focus.requestFocus();
                          } else if (qtyOf(l.qty) <= 0) {
                            l.qtyFocus.requestFocus();
                          } else if (l.price.text.trim().isEmpty) {
                            l.priceFocus.requestFocus();
                          } else if (i == lines.length - 1) {
                            _addLine();
                          } else {
                            _focusLine(i + 1, lines[i + 1].focus);
                          }
                        },
                      ),
                    ),
                  ),
                ),
                gap(6),
                SizedBox(
                  width: _fieldW,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: _figured(
                        () => Text(
                          fmtMoney(_lineTotal(l), cur),
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),
                if (!isReturn) ...[
                  _stockCell(l.productId == null ? null : l.stockBase),
                  _figured(() {
                    final note = _stockNote(l);
                    return _stockCell(
                      note == null ? null : _expected(l),
                      warn: note?.$2 ?? false,
                    );
                  }),
                ],
                SizedBox(
                  width: _delW,
                  child: isReturn
                      ? null
                      : ExcludeFocus(
                          child: IconButton(
                            tooltip: 'حذف البند (Ctrl+Delete)',
                            onPressed: lines.length > 1
                                ? () => _removeLine(i)
                                : null,
                            icon: const Icon(
                              Icons.close,
                              size: 18,
                              color: C.danger,
                            ),
                          ),
                        ),
                ),
              ],
            ),
            // the columns show the figures; a shortage is also spelled out
            if (!isReturn)
              _figured(() {
                final note = _stockNote(l);
                if (note == null || !note.$2) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsetsDirectional.only(start: 26, top: 2),
                  child: Text(
                    note.$1,
                    style: const TextStyle(
                      color: C.danger,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  /// Up and down stay in the same column of the neighbouring line.
  Widget _arrows(int i, FocusNode Function(_Line) field, Widget child) {
    void go(int to) {
      if (to >= 0 && to < lines.length) _focusLine(to, field(lines[to]));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => go(i - 1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => go(i + 1),
      },
      child: child,
    );
  }

  /// Rows as a spreadsheet copies them: material, [unit], quantity, [price].
  Future<void> _pasteLines() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final rows = [
      for (final r in (data?.text ?? '').split('\n'))
        if (r.trim().isNotEmpty) [for (final c in r.split('\t')) c.trim()],
    ];
    if (rows.isEmpty) {
      toast(
        context,
        'لا يوجد ما يُلصق: انسخ الأسطر من Excel أولاً',
        error: true,
      );
      return;
    }
    Opt? find(String name) {
      final n = fold(name);
      if (n.isEmpty) return null;
      // the label is "name  (code)"
      bool exact(Opt o) {
        final label = fold(o.label);
        final at = label.lastIndexOf(' (');
        return at > 0 &&
            (label.substring(0, at) == n ||
                label.substring(at + 2, label.length - 1) == n);
      }

      final hit = products.where(exact).firstOrNull;
      if (hit != null) return hit;
      final near = products.where((o) => fold(o.label).contains(n)).toList();
      return near.length == 1 ? near.first : null;
    }

    // a number as typed: no separators, Arabic digits read
    String? number(String s) {
      final v = shownNumber(s);
      return v == null
          ? null
          : Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');
    }

    final skipped = <String>[];
    for (final r in rows) {
      final product = find(r.first);
      final hasUnit = r.length > 1 && shownNumber(r[1]) == null;
      final at = hasUnit ? 2 : 1;
      final qty = r.length > at ? number(r[at]) : null;
      if (product == null || qty == null) {
        skipped.add(r.first);
        continue;
      }
      final empty = lines.where((l) => l.productId == null).firstOrNull;
      final l = empty ?? _Line();
      if (empty == null) _update(() => lines.add(l));
      await _onProduct(l, product);
      if (!mounted || !lines.contains(l)) return;
      if (hasUnit) {
        final u = l.units.where((u) => fold(u.label) == fold(r[1])).firstOrNull;
        if (u == null) {
          skipped.add('${r.first}: الوحدة ${r[1]}');
        } else if (u.id != l.unitId) {
          l.unitId = u.id as int;
          l.gen++;
          l.price.clear();
          await _refreshPrice(l);
          if (!mounted) return;
        }
      }
      l.qty.text = qty;
      final price = r.length > at + 1 ? number(r[at + 1]) : null;
      if (price != null) {
        l.price.text = price;
        l.newPrice();
        l.manualPrice = true;
      }
      _update(() {});
    }
    if (skipped.isNotEmpty) {
      toast(
        context,
        'لم تُلصق (راجع الاسم أو الكمية): ${skipped.join('، ')}',
        error: true,
      );
    }
  }
}
