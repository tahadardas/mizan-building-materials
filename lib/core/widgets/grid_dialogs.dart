// The filter of one column, and the chooser of the shown columns.
import '../../app/actions.dart';
import 'package:flutter/material.dart';

import '../../app/theme.dart';
import 'fields.dart';
import 'grid_model.dart';

/// The answer of the filter dialog: [filter] null removes it.
typedef FilterChoice = ({ColFilter? filter});

/// [values] maps each stored value of the column to how it is shown.
Future<FilterChoice?> showColumnFilter(
  BuildContext context, {
  required String title,
  required ColKind kind,
  required ColFilter? current,
  required Map<String, String> values,
}) => showDialog<FilterChoice>(
  context: context,
  builder: (_) => _FilterDialog(title, kind, current, values),
);

class _FilterDialog extends StatefulWidget {
  const _FilterDialog(this.title, this.kind, this.current, this.values);
  final String title;
  final ColKind kind;
  final ColFilter? current;
  final Map<String, String> values;

  @override
  State<_FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<_FilterDialog> {
  late Op op = widget.current?.op ?? Op.of(widget.kind).first;
  late final a = TextEditingController(text: widget.current?.a);
  late final b = TextEditingController(text: widget.current?.b);
  final find = TextEditingController();
  late final chosen = {...?widget.current?.any};

  @override
  void dispose() {
    a.dispose();
    b.dispose();
    find.dispose();
    super.dispose();
  }

  /// Ticking values is a filter of its own, offered beside the conditions.
  bool get picking => op == Op.anyOf;

  void _done() {
    final f = picking
        ? (chosen.isEmpty ? null : ColFilter(Op.anyOf, any: chosen))
        : (op.needsValue && a.text.trim().isEmpty
              ? null
              : ColFilter(op, a: a.text.trim(), b: b.text.trim()));
    Navigator.pop(context, (filter: f));
  }

  Widget _input(TextEditingController c, String label) => TextField(
    controller: c,
    autofocus: c == a,
    textDirection: widget.kind == ColKind.text ? null : TextDirection.ltr,
    decoration: InputDecoration(
      labelText: label,
      hintText: widget.kind == ColKind.date ? '2026-01-31' : null,
    ),
    onSubmitted: (_) => _done(),
  );

  @override
  Widget build(BuildContext context) {
    final ops = [
      ...Op.of(widget.kind),
      if (widget.kind == ColKind.text && widget.values.isNotEmpty) Op.anyOf,
    ];
    final words = fold(find.text);
    final shown = [
      for (final e in widget.values.entries)
        if (fold(e.value).contains(words)) e,
    ];
    return AlertDialog(
      title: Text('تصفية: ${widget.title}'),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (ops.length > 1)
                DropdownButtonFormField<Op>(
                  initialValue: op,
                  decoration: const InputDecoration(labelText: 'الشرط'),
                  items: [
                    for (final o in ops)
                      DropdownMenuItem(value: o, child: Text(o.label)),
                  ],
                  onChanged: (o) => setState(() => op = o!),
                ),
              gap(),
              if (widget.kind == ColKind.date && !picking)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in datePresets(DateTime.now()).entries)
                      ActionChip(
                        label: Text(p.key),
                        onPressed: () => setState(() {
                          op = Op.between;
                          a.text = p.value.$1;
                          b.text = p.value.$2;
                          _done();
                        }),
                      ),
                  ],
                ),
              if (widget.kind == ColKind.date) gap(),
              if (!picking && op.needsValue)
                _input(a, op == Op.between ? 'من' : 'القيمة'),
              if (!picking && op == Op.between) ...[gap(), _input(b, 'إلى')],
              if (picking) ...[
                TextField(
                  controller: find,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: 'بحث في القيم',
                    prefixIcon: Icon(Icons.search, size: 18),
                  ),
                ),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setState(
                        () => chosen.addAll([for (final e in shown) e.key]),
                      ),
                      child: const Text('تحديد الكل'),
                    ),
                    TextButton(
                      onPressed: () => setState(chosen.clear),
                      child: const Text('إلغاء التحديد'),
                    ),
                  ],
                ),
                SizedBox(
                  height: 220,
                  width: 340,
                  child: ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) => CheckboxListTile(
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: chosen.contains(shown[i].key),
                      title: Text(
                        shown[i].value.isEmpty ? '(فارغ)' : shown[i].value,
                        style: const TextStyle(color: C.text),
                      ),
                      onChanged: (v) => setState(
                        () => v!
                            ? chosen.add(shown[i].key)
                            : chosen.remove(shown[i].key),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (widget.current != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (filter: null)),
            child: const Text('إزالة الفلتر'),
          ),
        TextButton(style: Act.close.quiet, 
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(onPressed: _done, child: const Text('تطبيق')),
      ],
    );
  }
}
