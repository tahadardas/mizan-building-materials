import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import 'common.dart';
import 'fields.dart';

/// Small modal form. [children] may call the provided setState to refresh.
Future<bool> formDialog(
  BuildContext context,
  String title,
  List<Widget> Function(StateSetter set) children,
  Future<void> Function() onSave, {
  double width = 520,
  String ok = 'حفظ',
  Widget Function(BuildContext dialogContext)? navBar,
}) async {
  final r = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FormDlg(title, children, onSave, width, ok, navBar),
  );
  return r ?? false;
}

class _FormDlg extends StatefulWidget {
  const _FormDlg(
    this.title,
    this.children,
    this.onSave,
    this.width,
    this.ok,
    this.navBar,
  );
  final Widget Function(BuildContext)? navBar;
  final String title, ok;
  final List<Widget> Function(StateSetter) children;
  final Future<void> Function() onSave;
  final double width;
  @override
  State<_FormDlg> createState() => _FS();
}

class _FS extends State<_FormDlg> {
  bool busy = false;

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final ok = await guard(context, widget.onSave, ok: 'تم الحفظ');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => KeyScope(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          Navigator.pop(context, false),
    },
    child: Dialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.width, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.navBar != null) ...[widget.navBar!(context), gap(8)],
              Text(
                widget.title,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: C.primary,
                ),
              ),
              gap(12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final c in widget.children(setState))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: c,
                        ),
                    ],
                  ),
                ),
              ),
              gap(8),
              Row(
                children: [
                  FilledButton(
                    onPressed: busy ? null : _save,
                    child: Text('${widget.ok} (Ctrl+S)'),
                  ),
                  gap(),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('إغلاق'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
