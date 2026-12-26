import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/common.dart';

void main() {
  testWidgets('a second press while the first is working does nothing', (
    t,
  ) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    var runs = 0;
    final gate = Completer<void>();
    Future<void> work() {
      runs++;
      return gate.future;
    }

    final first = guard(ctx, work);
    final second = guard(ctx, work);
    expect(await second, isFalse);
    gate.complete();
    expect(await first, isTrue);
    expect(runs, 1);
    // and the button works again afterwards
    expect(await guard(ctx, () async {}), isTrue);
  });
}
