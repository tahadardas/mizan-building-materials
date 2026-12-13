import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'common.dart';
import 'fields.dart';

/// One rule for every editing window: nothing typed is lost silently, and
/// nothing closes in the middle of saving. Covers Esc, the close buttons, the
/// system back action, moving to another document and closing the app.
mixin Unsaved<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// Every field that would be lost, as one comparable string.
  String snapshot();

  /// A save is running.
  bool get saving;

  String? _clean;
  late final AppLifecycleListener _exit;

  /// Call when the window has finished loading (or has just saved).
  void markClean() => _clean = snapshot();

  bool get isDirty => _clean != null && snapshot() != _clean;

  @override
  void initState() {
    super.initState();
    _exit = AppLifecycleListener(
      onExitRequested: () async =>
          await mayLeave() ? AppExitResponse.exit : AppExitResponse.cancel,
    );
  }

  @override
  void dispose() {
    _exit.dispose();
    super.dispose();
  }

  /// True when it is safe (or the user agreed) to drop this window.
  Future<bool> mayLeave() async {
    if (saving) {
      toast(context, 'انتظر حتى يكتمل الحفظ', error: true);
      return false;
    }
    // a name typed but not chosen is input too
    if (!isDirty && Picker.unresolved(context) == null) return true;
    return confirm(
      context,
      'توجد تعديلات غير محفوظة. هل تريد الإغلاق وتجاهلها؟',
    );
  }

  Future<void> closeWindow() async {
    if (await mayLeave() && mounted) Navigator.pop(context);
  }

  Widget guarded(Widget child) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) closeWindow();
    },
    child: child,
  );
}
