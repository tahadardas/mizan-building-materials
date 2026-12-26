import 'package:flutter/material.dart';

/// Gives [child] at least [min] logical pixels of height and scrolls when the
/// window is shorter (Windows scaling 125/150% on small screens).
class MinHeight extends StatelessWidget {
  const MinHeight(this.min, {super.key, required this.child});
  final double min;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, c) => SingleChildScrollView(
      child: SizedBox(
        height: c.maxHeight > min ? c.maxHeight : min,
        child: child,
      ),
    ),
  );
}
