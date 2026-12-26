import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/version.dart';

void main() {
  test('the shown version is the built one, in every place', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: $appVersion'),
    );
    expect(
      File('installer/mizan.iss').readAsStringSync(),
      contains('#define AppVersion "${appVersion.split('+').first}"'),
    );
  });
}
