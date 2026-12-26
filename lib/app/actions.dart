// What a button does decides its colour, the same on every screen. A button
// keeps its words and icon, so the colour is never the only sign.
import 'package:flutter/material.dart';

enum Act {
  add(Color(0xFF15803D), Color(0xFF166534), Color(0xFF14532D)),
  edit(
    Color(0xFFF2B705),
    Color(0xFFEAB308),
    Color(0xFFCA8A04),
    on: Color(0xFF18181B),
    ink: Color(0xFF92600A),
  ),
  delete(Color(0xFFDC2626), Color(0xFFB91C1C), Color(0xFF991B1B)),
  save(Color(0xFF18181B), Color(0xFF27272A), Color(0xFF3F3F46)),
  print(Color(0xFF2563EB), Color(0xFF1D4ED8), Color(0xFF1E40AF)),
  close(Color(0xFF64748B), Color(0xFF526075), Color(0xFF475569));

  const Act(this.base, this.hover, this.pressed, {Color? on, Color? ink})
    : on = on ?? Colors.white,
      _ink = ink;
  final Color base, hover, pressed, on;
  final Color? _ink;

  /// The colour for words and icons on a light ground.
  Color get ink => _ink ?? base;

  /// A filled button. Disabled and focused looks stay the theme's.
  ButtonStyle get filled => ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled)
          ? null
          : s.contains(WidgetState.pressed)
          ? pressed
          : s.contains(WidgetState.hovered)
          ? hover
          : base,
    ),
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? null : on,
    ),
  );

  /// An outlined or a plain button: the colour is in its words and icon.
  ButtonStyle get quiet {
    final words = WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? null : ink,
    );
    return ButtonStyle(
      foregroundColor: words,
      iconColor: words,
      overlayColor: WidgetStatePropertyAll(base.withValues(alpha: .1)),
    );
  }

  /// The kind of a menu line or a small action, told by its icon.
  static Act? ofIcon(IconData? i) => switch (i) {
    Icons.delete ||
    Icons.delete_outline ||
    Icons.delete_forever_outlined ||
    Icons.block => delete,
    Icons.edit || Icons.edit_outlined => edit,
    Icons.add || Icons.add_circle_outline => add,
    Icons.print || Icons.picture_as_pdf || Icons.preview_outlined => print,
    _ => null,
  };

  /// The kind of the button that answers "are you sure", told by its word.
  static Act? ofAnswer(String word) =>
      word.startsWith('حذف') || word.startsWith('إلغاء') ? delete : null;
}
