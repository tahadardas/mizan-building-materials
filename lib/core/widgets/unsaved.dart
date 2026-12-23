import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'common.dart';
import 'fields.dart';
import 'windows.dart';

/// The one answer to "may the program close?". Every open window is asked
/// before anything is shut down: with separate listeners the database was
/// closed even when the person then chose to stay.
class AppExit {
  static final _windows = <Future<bool> Function()>[];
  static Future<void> Function()? _closing;
  static AppLifecycleListener? _listener;

  /// Work to do once closing is agreed: the backup and closing the database.
  static set closing(Future<void> Function()? job) {
    _closing = job;
    _listen();
  }

  /// Every open window agrees to be closed; newest first.
  static Future<bool> askAll() async {
    for (final ask in List.of(_windows.reversed)) {
      if (!await ask()) return false;
    }
    return true;
  }

  /// For an editing window that is not an [Unsaved] state.
  static void register(Future<bool> Function() ask) {
    _listen();
    _windows.add(ask);
  }

  static void unregister(Future<bool> Function() ask) => _windows.remove(ask);

  static void _listen() => _listener ??= AppLifecycleListener(
    onExitRequested: () async {
      if (!await askAll()) return AppExitResponse.cancel;
      await _closing?.call();
      return AppExitResponse.exit;
    },
  );
}

/// One rule for every editing window: nothing typed is lost silently, and
/// nothing closes in the middle of saving. Covers Esc, the close buttons, the
/// system back action, moving to another document and closing the app.
mixin Unsaved<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// Every field that would be lost, as one comparable string.
  String snapshot();

  /// A save is running.
  bool get saving;

  String? _clean;

  /// Call when the window has finished loading (or has just saved).
  void markClean() => _clean = snapshot();

  bool get isDirty => _clean != null && snapshot() != _clean;

  @override
  void initState() {
    super.initState();
    AppExit._listen();
    AppExit._windows.add(mayLeave);
  }

  @override
  void dispose() {
    AppExit._windows.remove(mayLeave);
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
    // a minimised window must be seen to be answered
    Windows.i.reveal(context);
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
