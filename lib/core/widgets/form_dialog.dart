import '../../app/actions.dart';
import 'commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/theme.dart';
import 'busy.dart';
import 'common.dart';
import 'fields.dart';
import 'unsaved.dart';
import 'windows.dart';

/// Small modal form. [children] may call the provided setState to refresh.
Future<bool> formDialog(
  BuildContext context,
  String title,
  List<Widget> Function(StateSetter set) children,
  Future<void> Function() onSave, {
  double width = 520,
  String ok = 'حفظ',
  Widget Function(BuildContext dialogContext)? navBar,
  // a form that needs nothing from the screen behind can be its own window
  bool window = false,
  String? windowKey,
}) async {
  Widget form(BuildContext _) =>
      _FormDlg(title, children, onSave, width, ok, navBar);
  final r = await (window
      ? Windows.i.open<bool>(
          context,
          title: title,
          key: windowKey,
          size: Size(width + 60, 720),
          builder: form,
        )
      : showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: form,
        ));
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

  /// What each text field held when it first appeared.
  final _initial = <TextEditingController, String>{};

  void _watch(Element e) {
    final w = e.widget;
    if (w is EditableText) {
      _initial.putIfAbsent(w.controller, () => w.controller.text);
    }
    e.visitChildren(_watch);
  }

  @override
  void initState() {
    super.initState();
    AppExit.register(_mayLeave);
  }

  @override
  void dispose() {
    AppExit.unregister(_mayLeave);
    super.dispose();
  }

  Future<bool> _mayLeave() async {
    if (busy) return false;
    if (!_initial.entries.any((e) => e.key.text != e.value)) return true;
    Windows.i.reveal(context);
    return confirm(
      context,
      'توجد تعديلات غير محفوظة. هل تريد الإغلاق وتجاهلها؟',
    );
  }

  Future<void> _close() async {
    if (await _mayLeave() && mounted) Navigator.pop(context, false);
  }

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final ok = await guard(context, widget.onSave, ok: 'تم الحفظ');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.visitChildElements(_watch);
    });
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _close();
      },
      child: _window(context),
    );
  }

  /// Every form that changes a saved record is titled «تعديل …».
  bool get editing => widget.title.startsWith('تعديل');

  Widget _window(BuildContext context) => KeyScope(
    bindings: {
      once(LogicalKeyboardKey.keyS, control: true): _save,
      once(LogicalKeyboardKey.escape): _close,
    },
    child: Dialog(
      shape: editing ? editShape : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.width, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (editing) ...[const EditBanner(), gap(8)],
              if (widget.navBar != null) ...[widget.navBar!(context), gap(8)],
              Text(
                widget.title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: editing ? C.danger : C.primary,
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
                  BusyButton(
                    busy: busy,
                    onPressed: busy ? null : _save,
                    label: '${widget.ok} (Ctrl+S)',
                  ),
                  gap(),
                  OutlinedButton(style: Act.close.quiet, onPressed: _close, child: const Text('إغلاق')),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
