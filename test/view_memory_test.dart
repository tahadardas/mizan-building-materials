import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/view_memory.dart';

void main() {
  testWidgets('filters come back as left; defaults are not frozen', (t) async {
    late WidgetRef ref;
    await t.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (_, r, _) {
            ref = r;
            return const SizedBox();
          },
        ),
      ),
    );
    final first = Kept(ref, 'list');
    first.text('q').text = 'رمل';
    first.text('to', '2026-01-01').text = '2026-01-01'; // unchanged default
    final again = Kept(ref, 'list');
    expect(again.text('q').text, 'رمل');
    expect(again.text('to', '2026-01-02').text, '2026-01-02');
    expect(Kept(ref, 'other').text('q').text, '');
  });
}
