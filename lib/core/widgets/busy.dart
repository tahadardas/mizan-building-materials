import '../../app/actions.dart';
import 'dart:async';

import 'package:flutter/material.dart';

/// The one small "working" mark used beside a button label.
class Spin extends StatelessWidget {
  const Spin({super.key});
  @override
  Widget build(BuildContext context) => const SizedBox(
    width: 16,
    height: 16,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      semanticsLabel: 'جارٍ التنفيذ',
    ),
  );
}

enum BusyKind { filled, outlined }

/// A button that shows it is working and cannot be pressed twice. It tracks its
/// own press; [busy] is for work started from the keyboard.
class BusyButton extends StatefulWidget {
  const BusyButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.kind = BusyKind.filled,
    this.act,
  });

  /// What the button does, when that is not saving.
  final Act? act;

  final String label;
  final IconData? icon;
  final FutureOr<void> Function()? onPressed;
  final bool busy;
  final BusyKind kind;

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool running = false;

  Future<void> _press() async {
    if (running) return;
    setState(() => running = true);
    try {
      await widget.onPressed!();
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final working = running || widget.busy;
    // while a question is open the program waits for the person, not the
    // other way round
    final spin = working && (ModalRoute.of(context)?.isCurrent ?? true);
    final mark = spin
        ? const Spin()
        : widget.icon == null
        ? null
        : Icon(widget.icon, size: 18);
    final child = mark == null
        ? Text(widget.label)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              mark,
              const SizedBox(width: 8),
              Flexible(child: Text(widget.label)),
            ],
          );
    final onPressed = working || widget.onPressed == null ? null : _press;
    return widget.kind == BusyKind.filled
        ? FilledButton(
            style: widget.act?.filled,
            onPressed: onPressed,
            child: child,
          )
        : OutlinedButton(
            style: widget.act?.quiet,
            onPressed: onPressed,
            child: child,
          );
  }
}

/// Covers the window with a message while [job] runs, for work during which
/// nothing else may be touched.
Future<T> blocking<T>(
  BuildContext context,
  String message,
  Future<T> Function() job,
) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 3),
            const SizedBox(width: 16),
            Flexible(child: Text(message)),
          ],
        ),
      ),
    ),
  );
  unawaited(nav.push(route));
  try {
    return await job();
  } finally {
    if (route.isActive) nav.removeRoute(route);
  }
}
