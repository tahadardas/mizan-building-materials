// How one user likes the program drawn: zoom, table density and table text.
// Kept in the database per user, so it follows them and is part of a backup.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';

enum Density {
  compact('مضغوط', 30),
  normal('عادي', 36),
  comfortable('مريح', 44);

  const Density(this.label, this.row);
  final String label;
  final double row;
}

class ViewPrefs {
  const ViewPrefs({
    this.zoom = 1,
    this.density = Density.normal,
    this.tableText = 0,
  });
  final double zoom;
  final Density density;

  /// Points added to the text of tables.
  final int tableText;

  ViewPrefs copy({double? zoom, Density? density, int? tableText}) => ViewPrefs(
    zoom: zoom ?? this.zoom,
    density: density ?? this.density,
    tableText: tableText ?? this.tableText,
  );

  static const steps = [.75, .8, .9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0];

  /// The largest zoom a window holds: what is left to lay out on never drops
  /// below the smallest size every screen is checked at.
  static double limit(Size window) {
    final fit = math.min(window.width / 910, window.height / 510);
    return steps.lastWhere((s) => s <= math.max(1.0, fit));
  }

  ViewPrefs stepped(int by, Size window) {
    final top = steps.indexOf(limit(window));
    final now = steps.indexOf(math.min(zoom, limit(window)));
    final at = (now < 0 ? steps.indexOf(1.0) : now) + by;
    return copy(zoom: steps[at.clamp(0, top)]);
  }
}

/// One for the window: tables read it without a provider.
final viewPrefs = ValueNotifier(const ViewPrefs());

class _Prefs extends InheritedWidget {
  const _Prefs(this.value, {required super.child});
  final ViewPrefs value;
  @override
  bool updateShouldNotify(_Prefs old) =>
      old.value.density != value.density ||
      old.value.tableText != value.tableText;
}

ViewPrefs viewPrefsOf(BuildContext c) =>
    c.dependOnInheritedWidgetOfExactType<_Prefs>()?.value ?? viewPrefs.value;

/// Ctrl+wheel zooms, so the list under the pointer must not scroll meanwhile.
class _HoldWhileZooming extends ClampingScrollPhysics {
  const _HoldWhileZooming({super.parent});
  @override
  _HoldWhileZooming applyTo(ScrollPhysics? ancestor) =>
      _HoldWhileZooming(parent: buildParent(ancestor));
  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      !HardwareKeyboard.instance.isControlPressed &&
      super.shouldAcceptUserOffset(position);
}

/// Lays everything below on a smaller or larger sheet and draws that sheet to
/// fill the window: text, fields, menus and hit areas all follow.
class ZoomScope extends ConsumerStatefulWidget {
  const ZoomScope({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<ZoomScope> createState() => _ZoomScopeState();
}

class _ZoomScopeState extends ConsumerState<ZoomScope> {
  Size _window = const Size(1366, 768);
  int? _user;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (e is KeyUpEvent || !HardwareKeyboard.instance.isControlPressed) {
      return false;
    }
    // by the key's place, so an Arabic layout zooms too
    final k = e.physicalKey;
    if (k == PhysicalKeyboardKey.equal || k == PhysicalKeyboardKey.numpadAdd) {
      _set(viewPrefs.value.stepped(1, _window));
    } else if (k == PhysicalKeyboardKey.minus ||
        k == PhysicalKeyboardKey.numpadSubtract) {
      _set(viewPrefs.value.stepped(-1, _window));
    } else if (k == PhysicalKeyboardKey.digit0 ||
        k == PhysicalKeyboardKey.numpad0) {
      _set(viewPrefs.value.copy(zoom: 1));
    } else {
      return false;
    }
    return true;
  }

  void _set(ViewPrefs next) {
    viewPrefs.value = next;
    saveViewPrefs(ref);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(sessionProvider.select((s) => s?.userId));
    if (user != _user) {
      _user = user;
      loadViewPrefs(ref);
    }
    return LayoutBuilder(
      builder: (context, box) {
        _window = box.biggest;
        return ValueListenableBuilder(
          valueListenable: viewPrefs,
          builder: (context, prefs, _) {
            final z = math.min(prefs.zoom, ViewPrefs.limit(_window));
            final sheet = _window / z;
            final media = MediaQuery.of(context);
            return Listener(
              onPointerSignal: (e) {
                if (e is PointerScrollEvent &&
                    HardwareKeyboard.instance.isControlPressed) {
                  _set(
                    viewPrefs.value.stepped(
                      e.scrollDelta.dy < 0 ? 1 : -1,
                      _window,
                    ),
                  );
                }
              },
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(physics: const _HoldWhileZooming()),
                child: _Prefs(
                  prefs,
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox.fromSize(
                      size: sheet,
                      child: MediaQuery(
                        data: media.copyWith(
                          size: sheet,
                          devicePixelRatio: media.devicePixelRatio * z,
                        ),
                        child: widget.child,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

Future<void> loadViewPrefs(WidgetRef ref) async {
  final user = ref.read(sessionProvider)?.userId;
  if (user == null) {
    viewPrefs.value = const ViewPrefs();
    return;
  }
  final acc = ref.read(servicesProvider).accounting;
  final zoom = double.tryParse(await acc.setting('ui_zoom:$user'));
  final density = await acc.setting('ui_density:$user');
  final text = int.tryParse(await acc.setting('ui_table_text:$user'));
  viewPrefs.value = ViewPrefs(
    zoom: ViewPrefs.steps.contains(zoom) ? zoom! : 1,
    density: Density.values.asNameMap()[density] ?? Density.normal,
    tableText: (text ?? 0).clamp(0, 4),
  );
}

Future<void> saveViewPrefs(WidgetRef ref) async {
  final user = ref.read(sessionProvider)?.userId;
  if (user == null) return;
  final acc = ref.read(servicesProvider).accounting;
  final v = viewPrefs.value;
  try {
    await acc.setSetting('ui_zoom:$user', '${v.zoom}');
    await acc.setSetting('ui_density:$user', v.density.name);
    await acc.setSetting('ui_table_text:$user', '${v.tableText}');
  } catch (_) {
    // a viewing window cannot write; the choice then lasts until it closes
  }
}

/// The strip at the bottom of the program: zoom and table display.
class ZoomBar extends ConsumerWidget {
  const ZoomBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ValueListenableBuilder(
    valueListenable: viewPrefs,
    builder: (context, v, _) {
      // what is drawn now, which a small window may hold below the choice
      final size = MediaQuery.sizeOf(context);
      final window =
          size *
          (MediaQuery.devicePixelRatioOf(context) /
              View.of(context).devicePixelRatio);
      final shown = math.min(v.zoom, ViewPrefs.limit(window));
      void set(ViewPrefs next) {
        viewPrefs.value = next;
        saveViewPrefs(ref);
      }

      Widget button(IconData icon, String tip, VoidCallback onTap) =>
          IconButton(
            icon: Icon(icon, size: 16),
            tooltip: tip,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 24),
            onPressed: onTap,
          );

      return SizedBox(
        height: 26,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            PopupMenuButton<Object>(
              tooltip: 'عرض الجداول',
              icon: const Icon(Icons.table_rows_outlined, size: 16),
              padding: EdgeInsets.zero,
              onSelected: (o) => set(
                o is Density ? v.copy(density: o) : v.copy(tableText: o as int),
              ),
              itemBuilder: (_) => [
                for (final d in Density.values)
                  CheckedPopupMenuItem(
                    value: d,
                    checked: v.density == d,
                    child: Text(d.label),
                  ),
                const PopupMenuDivider(),
                for (final (t, label) in [
                  (0, 'خط الجداول: عادي'),
                  (1, 'خط الجداول: أكبر'),
                  (3, 'خط الجداول: كبير'),
                ])
                  CheckedPopupMenuItem(
                    value: t,
                    checked: v.tableText == t,
                    child: Text(label),
                  ),
              ],
            ),
            button(Icons.remove, 'تصغير (Ctrl -)', () {
              set(v.stepped(-1, window));
            }),
            PopupMenuButton<double>(
              tooltip: 'نسبة التكبير (Ctrl 0 للوضع العادي)',
              onSelected: (z) => set(v.copy(zoom: z)),
              itemBuilder: (_) => [
                for (final s in ViewPrefs.steps)
                  if (s <= ViewPrefs.limit(window))
                    PopupMenuItem(
                      value: s,
                      child: Text('${(s * 100).round()}%'),
                    ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '${(shown * 100).round()}%',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
            button(Icons.add, 'تكبير (Ctrl +)', () {
              set(v.stepped(1, window));
            }),
          ],
        ),
      );
    },
  );
}
