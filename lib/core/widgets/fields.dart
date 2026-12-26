import 'common.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../fixed.dart';

class Opt {
  const Opt(this.id, this.label, [this.extra, this.keys = '']);
  final Object id;
  final String label;
  final Object? extra;

  /// Searchable but not shown: phone, code, barcode.
  final String keys;
}

final _numFmt = FilteringTextInputFormatter.allow(
  RegExp(r'[0-9٠-٩۰-۹.,،٫٬\-]'),
);

/// Groups the integer part with thousands separators while typing
/// (1234567.5 -> 1,234,567.5). The caret keeps its position relative to the end.
class ThousandsFormatter extends TextInputFormatter {
  const ThousandsFormatter();
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue v) {
    // what this edit inserted (typed or pasted)
    var head = 0;
    while (head < old.text.length &&
        head < v.text.length &&
        old.text[head] == v.text[head]) {
      head++;
    }
    var tail = 0;
    while (tail < old.text.length - head &&
        tail < v.text.length - head &&
        old.text[old.text.length - 1 - tail] ==
            v.text[v.text.length - 1 - tail]) {
      tail++;
    }
    final added = Fx.latinDigits(v.text.substring(head, v.text.length - tail));
    var text = v.text;
    if (added == ',' || added == '،') {
      // a typed comma is the decimal point, visibly: never dropped
      text = '${text.substring(0, head)}.${text.substring(head + 1)}';
    } else if (added.contains(RegExp('[,،٬]')) &&
        !RegExp(r'^-?\d{1,3}([,٬]\d{3})+(\.\d*)?$').hasMatch(added)) {
      return old; // ambiguous paste such as "1,5": keep what was there
    }
    final raw = Fx.latinDigits(text);
    // "1.2.3" and "12-5" are mistakes, never "1.23" or "125"
    final plain = raw.replaceAll(RegExp(r'[,٬\s]'), '');
    if ('.'.allMatches(plain).length > 1 || plain.lastIndexOf('-') > 0) {
      return old;
    }
    final neg = raw.startsWith('-');
    var t = raw.replaceAll(RegExp(r'[^0-9.]'), '');
    final dot = t.indexOf('.');
    var whole = dot < 0 ? t : t.substring(0, dot);
    final frac = dot < 0 ? null : t.substring(dot + 1);
    final sb = StringBuffer();
    for (var i = 0; i < whole.length; i++) {
      if (i > 0 && (whole.length - i) % 3 == 0) sb.write(',');
      sb.write(whole[i]);
    }
    final out = '${neg ? '-' : ''}$sb${frac == null ? '' : '.$frac'}';
    // keep the caret at the same distance from the end of the text
    final fromEnd = v.text.length - v.selection.end.clamp(0, v.text.length);
    final pos = (out.length - fromEnd).clamp(0, out.length);
    return TextEditingValue(
      text: out,
      selection: TextSelection.collapsed(offset: pos),
    );
  }
}

/// Text field; Enter moves to the next field.
class TF extends StatelessWidget {
  const TF(
    this.ctl,
    this.label, {
    super.key,
    this.num = false,
    this.readOnly = false,
    this.onChanged,
    this.autofocus = false,
    this.lines = 1,
    this.obscure = false,
    this.hint,
    this.suffix,
    this.onSubmit,
    this.focusNode,
    this.error,
  });
  final TextEditingController ctl;
  final String label;
  final bool num, readOnly, autofocus, obscure;
  final int lines;
  final String? hint;
  final Widget? suffix;
  final void Function(String)? onChanged;
  final VoidCallback? onSubmit;
  final FocusNode? focusNode;
  final String? error;

  @override
  Widget build(BuildContext context) => num && !readOnly
      ? Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (has) {
            if (has && !HardwareKeyboard.instance.physicalKeysPressed.isEmpty) {
              ctl.selection = TextSelection(
                baseOffset: 0,
                extentOffset: ctl.text.length,
              );
            }
          },
          child: _field(context),
        )
      : _field(context);

  Widget _field(BuildContext context) => TextField(
    controller: ctl,
    focusNode: focusNode,
    readOnly: readOnly,
    autofocus: autofocus,
    obscureText: obscure,
    minLines: lines,
    maxLines: lines,
    keyboardType: num
        ? const TextInputType.numberWithOptions(decimal: true, signed: true)
        : (lines > 1 ? TextInputType.multiline : TextInputType.text),
    textInputAction: lines > 1 ? TextInputAction.newline : TextInputAction.next,
    inputFormatters: num ? [_numFmt, const ThousandsFormatter()] : null,
    textAlign: num ? TextAlign.start : TextAlign.start,
    textDirection: num ? TextDirection.ltr : null,
    onChanged: onChanged,
    onSubmitted: (_) {
      if (onSubmit != null) {
        onSubmit!();
      } else if (lines == 1) {
        FocusScope.of(context).nextFocus();
      }
    },
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      errorText: error,
      suffixIcon: suffix,
      fillColor: readOnly ? C.readOnly : null,
      filled: readOnly,
    ),
  );
}

/// [text] (yyyy-mm-dd, or empty for today) moved by days or months; null when
/// it is not a whole date.
String? shiftDate(String text, {int days = 0, int months = 0}) {
  final t = text.trim();
  if (t.isNotEmpty && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(t)) return null;
  final d = t.isEmpty ? DateTime.now() : DateTime.tryParse(t);
  if (d == null) return null;
  // the 31st moved into a shorter month stays on that month's last day
  final last = DateTime.utc(d.year, d.month + months + 1, 0).day;
  final moved = months == 0
      ? DateTime.utc(d.year, d.month, d.day + days)
      : DateTime.utc(d.year, d.month + months, d.day > last ? last : d.day);
  return moved.toIso8601String().substring(0, 10);
}

/// Across the top of a window that changes something already saved.
class EditBanner extends StatelessWidget {
  const EditBanner({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: C.danger,
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Row(
      children: [
        Icon(Icons.edit, color: Colors.white, size: 18),
        SizedBox(width: 8),
        Expanded(
          child: Text(
            'وضع التعديل — أنت تعدّل سجلاً محفوظاً وليس جديداً',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
        ),
      ],
    ),
  );
}

/// The red frame that goes with [EditBanner].
const editShape = RoundedRectangleBorder(
  side: BorderSide(color: C.danger, width: 3),
  borderRadius: BorderRadius.all(Radius.circular(16)),
);

class DateF extends StatelessWidget {
  const DateF(this.ctl, this.label, {super.key, this.onChanged});
  final TextEditingController ctl;
  final String label;
  final VoidCallback? onChanged;

  /// Up/down move a day, right/left a month. Anything that is not a whole
  /// date is left alone, so the arrows still move the cursor while typing.
  KeyEventResult _arrows(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final step = {
      LogicalKeyboardKey.arrowUp: (1, 0),
      LogicalKeyboardKey.arrowDown: (-1, 0),
      LogicalKeyboardKey.arrowRight: (0, 1),
      LogicalKeyboardKey.arrowLeft: (0, -1),
    }[e.logicalKey];
    if (step == null) return KeyEventResult.ignored;
    final next = shiftDate(ctl.text, days: step.$1, months: step.$2);
    if (next == null) return KeyEventResult.ignored;
    ctl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    onChanged?.call();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _arrows,
    child: _field(context),
  );

  Widget _field(BuildContext context) => TextField(
    controller: ctl,
    textDirection: TextDirection.ltr,
    textInputAction: TextInputAction.next,
    onSubmitted: (_) => FocusScope.of(context).nextFocus(),
    onChanged: (_) => onChanged?.call(),
    decoration: InputDecoration(
      labelText: label,
      hintText: 'yyyy-mm-dd',
      suffixIcon: IconButton(
        icon: const Icon(Icons.calendar_month, size: 20),
        onPressed: () async {
          final init = DateTime.tryParse(ctl.text) ?? DateTime.now();
          final d = await showDatePicker(
            context: context,
            initialDate: init,
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
          );
          if (d != null) {
            ctl.text = d.toIso8601String().substring(0, 10);
            onChanged?.call();
          }
        },
      ),
    ),
  );
}

/// Dropdown over a fixed option list.
class DD extends StatelessWidget {
  const DD({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    this.allowNone = false,
  });
  final String label;
  final List<Opt> options;
  final Object? value;
  final ValueChanged<Object?> onChanged;
  final bool allowNone;

  @override
  Widget build(BuildContext context) {
    final has = options.any((o) => o.id == value);
    return DropdownButtonFormField<Object?>(
      initialValue: has ? value : null,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        if (allowNone) const DropdownMenuItem(value: null, child: Text('—')),
        for (final o in options)
          DropdownMenuItem(
            value: o.id,
            child: Text(o.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

/// Type-ahead picker (instant search + auto-complete).
/// Keyboard scope for dialogs: guarantees a focus target (so Esc / Ctrl+S
/// work even before any field is focused) and applies [bindings].
class KeyScope extends StatelessWidget {
  const KeyScope({super.key, required this.bindings, required this.child});
  final Map<ShortcutActivator, VoidCallback> bindings;
  final Widget child;
  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: bindings,
    child: Focus(autofocus: true, skipTraversal: true, child: child),
  );
}

/// Arabic-friendly normalisation for searching names.
String normAr(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[ً-ْـ]'), '')
    .replaceAll(RegExp('[أإآٱ]'), 'ا')
    .replaceAll('ى', 'ي')
    .replaceAll('ة', 'ه')
    .replaceAll('ؤ', 'و')
    .replaceAll('ئ', 'ي');

/// Normalised once per option: (label + hidden keys, its words).
final _normCache = Expando<(String, List<String>)>();
(String, List<String>) _norm(Opt o) => _normCache[o] ??= () {
  final t = normAr(o.keys.isEmpty ? o.label : '${o.label} ${o.keys}');
  return (t, t.split(RegExp(r'[\s()\-]+')));
}();

/// Every typed token must start a word of the label (or appear inside it):
/// "مح اح" finds "محمد احمد". Prefix matches rank first.
List<Opt> searchOpts(List<Opt> all, String query, {int limit = 40}) {
  final tokens = normAr(
    query,
  ).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return all.take(limit).toList();
  final scored = <(int, int, Opt)>[];
  for (var i = 0; i < all.length; i++) {
    final (label, words) = _norm(all[i]);
    var score = 0;
    var ok = true;
    for (final t in tokens) {
      if (words.any((w) => w.startsWith(t))) continue;
      if (!label.contains(t)) {
        ok = false;
        break;
      }
      score++;
    }
    if (ok) scored.add((score, i, all[i]));
  }
  scored.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return [for (final e in scored.take(limit)) e.$3];
}

/// Type-ahead record selector. The typed text and the selected record are
/// separate: as soon as the text no longer names the selection, the record is
/// dropped; text that names nothing blocks saving (see [unresolved]).
class Picker extends StatefulWidget {
  const Picker({
    super.key,
    required this.label,
    required this.options,
    this.value,
    required this.onChanged,
    this.autofocus = false,
    this.focusNode,
    this.noResults = 'لا توجد نتائج',
  });
  final FocusNode? focusNode;

  /// Shown when the typed name matches nothing: say how to go on.
  final String noResults;
  final String label;
  final List<Opt> options;
  final Object? value;
  final ValueChanged<Opt?> onChanged;
  final bool autofocus;

  static final _live = <_PickerState>{};

  /// Why nothing may be saved from the screen or dialog of [context]: a field
  /// holding a name that was never chosen from the list. Null when all is well.
  static String? unresolved(BuildContext context) {
    final route = ModalRoute.of(context);
    for (final p in _live) {
      if (p.mounted && p._invalid && ModalRoute.of(p.context) == route) {
        return '${p.widget.label}: «${p._c.text.trim()}» غير معتمد؛ اختره من القائمة أو امسح الحقل';
      }
    }
    return null;
  }

  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => _keep;
  bool _keep = false;

  static const _rowHeight = 40.0;
  late final TextEditingController _c;
  late final FocusNode _f;
  final _scroll = ScrollController();
  final _list = GlobalKey();
  Opt? _cur;

  bool get _invalid => _cur == null && _c.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _c = TextEditingController();
    _f = widget.focusNode ?? FocusNode();
    _f.addListener(_focusChanged);
    Picker._live.add(this);
    _sync();
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  void _sync() {
    _cur = widget.options.where((o) => o.id == widget.value).firstOrNull;
    _c.text = _cur?.label ?? '';
  }

  @override
  void didUpdateWidget(Picker old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && widget.value != _cur?.id) {
      _sync();
      return;
    }
    if (identical(old.options, widget.options)) return;
    final cur = _cur;
    if (cur != null) {
      // the list was reloaded: keep the record, take its current name
      final now = widget.options.where((o) => o.id == cur.id).firstOrNull;
      if (now != null) {
        _cur = now;
        if (_c.text == cur.label && now.label != cur.label) {
          _c.text = now.label;
        }
      }
    } else if (_c.text.isEmpty && widget.value != null) {
      _sync();
    }
  }

  @override
  void dispose() {
    Picker._live.remove(this);
    _f.removeListener(_focusChanged);
    _c.dispose();
    _scroll.dispose();
    if (widget.focusNode == null) _f.dispose();
    super.dispose();
  }

  void _typed(String t) {
    if (_cur != null && t.trim() != _cur!.label.trim()) {
      _cur = null;
      widget.onChanged(null);
    }
    setState(() {});
    _keep = _invalid;
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final none = _invalid && searchOpts(widget.options, _c.text).isEmpty;
    return RawAutocomplete<Opt>(
      textEditingController: _c,
      focusNode: _f,
      displayStringForOption: (o) => o.label,
      optionsBuilder: (t) {
        final q = t.text.trim();
        if (_cur != null && q == _cur!.label) return widget.options.take(40);
        return searchOpts(widget.options, q);
      },
      onSelected: (o) {
        setState(() => _cur = o);
        widget.onChanged(o);
        FocusScope.of(context).nextFocus();
      },
      // Esc belongs to the open list first; the app-wide shortcut would
      // otherwise close the whole dialog
      fieldViewBuilder: (ctx, c, f, submit) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, e) {
          if (e is! KeyDownEvent ||
              e.logicalKey != LogicalKeyboardKey.escape ||
              _list.currentContext == null) {
            return KeyEventResult.ignored;
          }
          // the list's actions are above this node, not above [ctx]
          Actions.invoke(node.context!, const DismissIntent());
          return KeyEventResult.handled;
        },
        child: TextField(
          controller: c,
          focusNode: f,
          autofocus: widget.autofocus,
          textInputAction: TextInputAction.next,
          onChanged: _typed,
          onSubmitted: (_) {
            // Enter picks the highlighted suggestion (arrow keys move it); a
            // name that matches nothing keeps the focus here
            final q = c.text.trim();
            if (q.isEmpty || (_cur != null && _cur!.label == q)) {
              FocusScope.of(ctx).nextFocus();
            } else if (searchOpts(widget.options, q).isEmpty) {
              f.requestFocus();
            } else {
              submit();
            }
          },
          decoration: InputDecoration(
            labelText: widget.label,
            suffixIcon: const Icon(Icons.arrow_drop_down),
            errorMaxLines: 2,
            errorText: none
                ? widget.noResults
                : (_invalid && !f.hasFocus ? 'اختر من القائمة' : null),
          ),
        ),
      ),
      optionsViewBuilder: (ctx, onSel, opts) {
        final list = opts.toList();
        final hi = AutocompleteHighlightedOption.of(ctx);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          // keep the highlighted row inside the visible part of the list
          if (!_scroll.hasClients) return;
          final p = _scroll.position, top = hi * _rowHeight;
          if (top < p.pixels) {
            _scroll.jumpTo(top);
          } else if (top + _rowHeight > p.pixels + p.viewportDimension) {
            _scroll.jumpTo(top + _rowHeight - p.viewportDimension);
          }
        });
        return Align(
          alignment: AlignmentDirectional.topStart,
          child: Material(
            key: _list, // mounted exactly while the list is open
            elevation: 4,
            borderRadius: BorderRadius.circular(6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240, maxWidth: 420),
              child: ListView.builder(
                controller: _scroll,
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemExtent: _rowHeight,
                itemCount: list.length,
                itemBuilder: (_, i) => Material(
                  color: i == hi
                      ? C.secondary.withValues(alpha: .25)
                      : C.surface,
                  child: InkWell(
                    onTap: () => onSel(list[i]),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          bidi(list[i].label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class AsyncBox<T> extends StatelessWidget {
  const AsyncBox({
    super.key,
    required this.future,
    required this.builder,
    this.onRetry,
  });
  final VoidCallback? onRetry;
  final Future<T> future;
  final Widget Function(BuildContext, T) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (c, s) {
      if (s.hasError)
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'تعذر التحميل. ${s.error}',
                style: const TextStyle(color: C.danger),
                textAlign: TextAlign.center,
              ),
              gap(),
              if (onRetry == null)
                const Text(
                  'انتقل إلى قسم آخر ثم عد للمحاولة من جديد',
                  style: TextStyle(color: C.muted),
                )
              else
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('إعادة المحاولة'),
                ),
            ],
          ),
        );
      if (!s.hasData)
        return const Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        );
      return builder(c, s.data as T);
    },
  );
}

/// Parses scaled values from controllers safely.
int moneyOf(TextEditingController c) => Fx.tryParse(c.text, Fx.mScale) ?? 0;
int qtyOf(TextEditingController c) => Fx.tryParse(c.text, Fx.qScale) ?? 0;
int rateOf(TextEditingController c) => Fx.tryParse(c.text, Fx.rScale) ?? 0;

Widget gap([double w = 10]) => SizedBox(width: w, height: w);

Widget pageTitle(String t, {List<Widget> actions = const []}) => Padding(
  padding: const EdgeInsets.only(bottom: 10),
  child: Row(
    children: [
      Flexible(
        child: Text(
          bidi(t),
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: C.primary,
          ),
        ),
      ),
      const SizedBox(width: 10),
      // actions wrap instead of overflowing on scaled/narrow screens
      Expanded(
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final a in actions)
              if (a is! SizedBox) a,
          ],
        ),
      ),
    ],
  ),
);
