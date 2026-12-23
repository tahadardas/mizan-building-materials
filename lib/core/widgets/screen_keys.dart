import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'windows.dart';

/// Screen layer of the keyboard commands: Ctrl+N (new) and Ctrl+F (search).
/// It listens without needing focus, but only while its screen is the visible
/// one: a dialog on top, or a hidden tab, silences it.
class ScreenKeys extends StatefulWidget {
  const ScreenKeys({super.key, this.onNew, this.search, required this.child});
  final VoidCallback? onNew;
  final FocusNode? search;
  final Widget child;
  @override
  State<ScreenKeys> createState() => _ScreenKeysState();
}

class _ScreenKeysState extends State<ScreenKeys> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent ||
        !HardwareKeyboard.instance.isControlPressed ||
        !mounted ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent == false ||
        // the keyboard belongs to the window being typed in
        Windows.idOf(FocusManager.instance.primaryFocus?.context) !=
            Windows.idOf(context)) {
      return false;
    }
    if (e.physicalKey == PhysicalKeyboardKey.keyN && widget.onNew != null) {
      widget.onNew!();
      return true;
    }
    if (e.physicalKey == PhysicalKeyboardKey.keyF && widget.search != null) {
      widget.search!.requestFocus();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
