import 'common.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import '../fixed.dart';

class Opt {
  const Opt(this.id, this.label, [this.extra]);
  final Object id;
  final String label;
  final Object? extra;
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
    final neg = raw.startsWith('-');
    var t = raw.replaceAll(RegExp(r'[^0-9.]'), '');
    final dot = t.indexOf('.');
    var whole = dot < 0 ? t : t.substring(0, dot);
    final frac = dot < 0 ? null : t.substring(dot + 1).replaceAll('.', '');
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
      suffixIcon: suffix,
      fillColor: readOnly ? const Color(0xFFF1F5F9) : null,
      filled: readOnly,
    ),
  );
}

class DateF extends StatelessWidget {
  const DateF(this.ctl, this.label, {super.key, this.onChanged});
  final TextEditingController ctl;
  final String label;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) => TextField(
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

/// Every typed token must start a word of the label (or appear inside it):
/// "مح اح" finds "محمد احمد". Prefix matches rank first.
List<Opt> searchOpts(List<Opt> all, String query, {int limit = 40}) {
  final tokens = normAr(
    query,
  ).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return all.take(limit).toList();
  final scored = <(int, Opt)>[];
  for (final o in all) {
    final label = normAr(o.label);
    final words = label.split(RegExp(r'[\s()\-]+'));
    var score = 0;
    var ok = true;
    for (final t in tokens) {
      if (words.any((w) => w.startsWith(t))) {
        score += 0;
      } else if (label.contains(t)) {
        score += 1;
      } else {
        ok = false;
        break;
      }
    }
    if (ok) scored.add((score, o));
  }
  scored.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final e in scored.take(limit)) e.$2];
}

class Picker extends StatefulWidget {
  const Picker({
    super.key,
    required this.label,
    required this.options,
    this.value,
    required this.onChanged,
    this.autofocus = false,
    this.focusNode,
  });
  final FocusNode? focusNode;
  final String label;
  final List<Opt> options;
  final Object? value;
  final ValueChanged<Opt?> onChanged;
  final bool autofocus;

  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> {
  late final TextEditingController _c;
  late final FocusNode _f;
  Opt? _cur;

  @override
  void initState() {
    super.initState();
    _c = TextEditingController();
    _f = widget.focusNode ?? FocusNode();
    _sync();
  }

  void _sync() {
    _cur = widget.options.where((o) => o.id == widget.value).firstOrNull;
    _c.text = _cur?.label ?? '';
  }

  @override
  void didUpdateWidget(Picker old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && widget.value != _cur?.id) _sync();
    if (old.options.length != widget.options.length) _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    if (widget.focusNode == null) _f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawAutocomplete<Opt>(
    textEditingController: _c,
    focusNode: _f,
    displayStringForOption: (o) => o.label,
    optionsBuilder: (t) {
      final q = t.text.trim();
      if (_cur != null && q == _cur!.label) return widget.options.take(40);
      return searchOpts(widget.options, q);
    },
    onSelected: (o) {
      _cur = o;
      widget.onChanged(o);
      FocusScope.of(context).nextFocus();
    },
    fieldViewBuilder: (ctx, c, f, submit) => TextField(
      controller: c,
      focusNode: f,
      autofocus: widget.autofocus,
      textInputAction: TextInputAction.next,
      onChanged: (t) {
        if (t.isEmpty && _cur != null) {
          _cur = null;
          widget.onChanged(null);
        }
      },
      onSubmitted: (_) {
        // Enter picks the highlighted suggestion (arrow keys move it)
        final q = c.text.trim();
        if (_cur != null && _cur!.label == q) {
          FocusScope.of(ctx).nextFocus();
          return;
        }
        final hits = searchOpts(widget.options, q);
        if (hits.isEmpty) {
          FocusScope.of(ctx).nextFocus();
          return;
        }
        submit();
      },
      decoration: InputDecoration(
        labelText: widget.label,
        suffixIcon: const Icon(Icons.arrow_drop_down),
      ),
    ),
    optionsViewBuilder: (ctx, onSel, opts) {
      final list = opts.toList();
      final hi = AutocompleteHighlightedOption.of(ctx);
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260, maxWidth: 420),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemCount: list.length,
              itemBuilder: (_, i) {
                final selected = i == hi;
                if (selected) {
                  SchedulerBinding.instance.addPostFrameCallback((_) {
                    if (ctx.mounted)
                      Scrollable.ensureVisible(ctx, alignment: 0.5);
                  });
                }
                return ListTile(
                  dense: true,
                  selected: selected,
                  tileColor: selected
                      ? C.secondary.withValues(alpha: .18)
                      : null,
                  title: Text(list[i].label),
                  onTap: () => onSel(list[i]),
                );
              },
            ),
          ),
        ),
      );
    },
  );
}

class AsyncBox<T> extends StatelessWidget {
  const AsyncBox({super.key, required this.future, required this.builder});
  final Future<T> future;
  final Widget Function(BuildContext, T) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (c, s) {
      if (s.hasError)
        return Center(
          child: Text(
            'تعذر التحميل: ${s.error}',
            style: const TextStyle(color: C.danger),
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
