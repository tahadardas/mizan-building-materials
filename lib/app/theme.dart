import 'package:flutter/material.dart';

class C {
  // identity: black with yellow accents. Yellow is for fills and indicators
  // only; text on light backgrounds uses the darker [accent].
  static const primary = Color(0xFF18181B);
  static const secondary = Color(0xFFF2B705);
  static const accent = Color(0xFF7A5C00);
  static const bg = Color(0xFFF1F5F9);
  static const surface = Colors.white;
  static const text = Color(0xFF1E293B);
  static const success = Color(0xFF15803D);
  static const danger = Color(0xFFDC2626);
  static const muted = Color(0xFF64748B);
  static const line = Color(0xFFE2E8F0);
  static const stripe = Color(0xFFF8FAFC);
  static const warning = Color(0xFFD97706);
  static const readOnly = bg;
  static const dangerTint = Color(0xFFFDE2E2);

  /// Row tints of the statement, one per kind of movement.
  static const tints = <String, Color>{
    'sale': Color(0xFFDCFCE7),
    'sale_return': Color(0xFFFEF9C3),
    'purchase': Color(0xFFFFEDD5),
    'purchase_return': Color(0xFFFCE7F3),
    'receipt': Color(0xFFDBEAFE),
    'payment': Color(0xFFEDE9FE),
    'rental': Color(0xFFCFFAFE),
  };
}

/// Shared sizes, so screens do not choose their own.
class D {
  static const radius = 6.0;
  static const button = 38.0;
  static const focus = 2.0;
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: C.primary,
    primary: C.primary,
    secondary: C.secondary,
    surface: C.surface,
    error: C.danger,
  );
  const radius = BorderRadius.all(Radius.circular(D.radius));
  // the keyboard is the main tool here: whatever holds it is plainly marked
  WidgetStateProperty<BorderSide?> ring(Color color, [BorderSide? rest]) =>
      WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.focused)
            ? BorderSide(color: color, width: D.focus)
            : rest,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Cairo',
    scaffoldBackgroundColor: C.bg,
    visualDensity: VisualDensity.compact,
    textTheme: ThemeData.light().textTheme.apply(
      fontFamily: 'Cairo',
      bodyColor: C.text,
      displayColor: C.text,
    ),
    inputDecorationTheme: const InputDecorationTheme(
      isDense: true,
      border: OutlineInputBorder(borderRadius: radius),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: C.accent, width: D.focus),
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: radius),
        minimumSize: const Size(0, D.button),
      ).copyWith(side: ring(C.secondary)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: radius),
        minimumSize: const Size(0, D.button),
      ).copyWith(side: ring(C.accent, const BorderSide(color: C.muted))),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: radius),
      ).copyWith(side: ring(C.accent)),
    ),
    focusColor: C.secondary.withValues(alpha: .28),
    dialogTheme: DialogThemeData(
      backgroundColor: C.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    dividerTheme: const DividerThemeData(color: C.line, space: 1),
    cardTheme: const CardThemeData(
      color: C.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: C.line),
      ),
    ),
  );
}
