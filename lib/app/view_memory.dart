import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'providers.dart';

/// Filters of the screens, so that returning to a section finds it as it was
/// left. Lives with the session: signing out forgets everything.
final viewMemoryProvider = Provider<Map<String, Object?>>((ref) {
  ref.watch(sessionProvider);
  return <String, Object?>{};
});

/// The remembered values of one screen. Only what differs from the default is
/// kept, so "today" stays today and not the day the screen was first opened.
class Kept {
  Kept(WidgetRef ref, this.screen) : _m = ref.read(viewMemoryProvider);
  final String screen;
  final Map<String, Object?> _m;

  T get<T>(String name, T fallback) => (_m['$screen.$name'] as T?) ?? fallback;

  void set(String name, Object? value) => _m['$screen.$name'] = value;

  /// A text filter that remembers itself.
  TextEditingController text(String name, [String fallback = '']) {
    final c = TextEditingController(text: get(name, fallback));
    c.addListener(() => set(name, c.text == fallback ? null : c.text));
    return c;
  }
}

/// One choice for every statement, hidden until asked for.
bool undoneShown(WidgetRef ref) =>
    ref.read(viewMemoryProvider)['statements.undone'] == true;

/// The switch of that choice, above a statement.
class UndoneChip extends ConsumerStatefulWidget {
  const UndoneChip({super.key, required this.onChanged});
  final VoidCallback onChanged;

  @override
  ConsumerState<UndoneChip> createState() => _UndoneChipState();
}

class _UndoneChipState extends ConsumerState<UndoneChip> {
  @override
  Widget build(BuildContext context) => FilterChip(
    label: const Text('إظهار الملغاة'),
    tooltip: 'المستندات الملغاة أو المصحّحة وقيودها العكسية',
    selected: undoneShown(ref),
    onSelected: (v) {
      setState(() => ref.read(viewMemoryProvider)['statements.undone'] = v);
      widget.onChanged();
    },
  );
}
