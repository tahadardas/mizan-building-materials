import 'package:flutter/services.dart';

const _window = MethodChannel('mizan/window');

String appTitle(String centerName) =>
    centerName.trim().isEmpty ? 'ميزان' : 'ميزان - ${centerName.trim()}';

/// Names the Windows title bar; Flutter's own app title does not reach it.
Future<void> setWindowTitle(String title) async {
  try {
    await _window.invokeMethod<void>('setTitle', title);
  } on MissingPluginException {
    // no native window behind it, as in a test
  }
}
