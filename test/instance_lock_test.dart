// Two copies of the program must never work on one database.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/instance_lock.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('mizan_lock'));
  tearDown(() => dir.delete(recursive: true));

  test('the second holder is turned away until the first lets go', () async {
    final file = File('${dir.path}/mizan.lock');
    final first = await lockInstance(file, wait: Duration.zero);
    expect(first, isNotNull);
    expect(await lockInstance(file, wait: Duration.zero), isNull);
    await first!.close();
    final next = await lockInstance(file, wait: Duration.zero);
    expect(next, isNotNull);
    await next!.close();
  });
}
