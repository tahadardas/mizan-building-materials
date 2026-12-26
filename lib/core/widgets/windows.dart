// Several windows at once inside the program. Each window has its own navigator,
// so an ordinary dialog, its questions and its pickers live entirely inside it.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'commands.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';

class _Win {
  _Win(this.id, this.title, this.key, this.builder, this.rect, this.depth);
  final int id;
  final String title;
  final String? key;
  final WidgetBuilder builder;
  Rect rect;
  bool minimised = false, maximised = false;

  /// Dialogs the main screens had open when this window last came forward.
  int depth;
  final done = Completer<Object?>();
  final navigator = GlobalKey<NavigatorState>();
  final focus = FocusScopeNode();
}

/// Tells the widgets of a window which window they are in.
class _WinScope extends InheritedWidget {
  const _WinScope(this.id, {required super.child});
  final int id;
  @override
  bool updateShouldNotify(_WinScope old) => old.id != id;
}

/// Counts the modal dialogs of the main screens: one opened after a window
/// covers it until it is closed.
class _Depth extends NavigatorObserver {
  _Depth(this.changed);
  final VoidCallback changed;
  final _popups = <Route<dynamic>>{};
  int get depth => _popups.length;

  void _add(Route<dynamic>? r) {
    if (r is PopupRoute && _popups.add(r)) changed();
  }

  void _remove(Route<dynamic>? r) {
    if (_popups.remove(r)) changed();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _add(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _remove(oldRoute);
    _add(newRoute);
  }
}

class Windows extends ChangeNotifier {
  /// The program's top bar: windows open below it, so its buttons stay usable.
  static const _top = 52.0, _tasks = 40.0;
  Windows._();
  static final i = Windows._();

  /// Give this to the app's navigator.
  late final _depth = _Depth(_changed);
  NavigatorObserver get observer => _depth;

  final _list = <_Win>[];
  var _next = 0;
  Size _area = const Size(1280, 720);
  bool _active = false;
  final _toasts = GlobalKey<OverlayState>();

  /// Keys of the main screen, so that they work inside a window too.
  Map<ShortcutActivator, VoidCallback> shortcuts = const {};

  /// Where messages are drawn so that no window hides them.
  OverlayState? get toasts => _active ? _toasts.currentState : null;

  /// A context that outlives the screen or window that asked: use it to open
  /// the next one.
  BuildContext stable(BuildContext c) =>
      _active ? observer.navigator?.overlay?.context ?? c : c;

  /// The window [c] belongs to, or null on the main screens.
  static int? idOf(BuildContext? c) => c == null || !c.mounted
      ? null
      : c.getInheritedWidgetOfExactType<_WinScope>()?.id;

  void _changed() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
    } else {
      notifyListeners();
    }
  }

  /// Opens a window; the result is what its dialog is closed with. Without a
  /// [WindowLayer] it is an ordinary dialog. A [key] is open only once.
  Future<T?> open<T>(
    BuildContext context, {
    required String title,
    required WidgetBuilder builder,
    String? key,
    Size size = const Size(760, 720),
  }) {
    if (!_active) {
      return showDialog<T>(
        context: context,
        barrierDismissible: false,
        builder: builder,
      );
    }
    final same = key == null
        ? null
        : _list.where((w) => w.key == key).firstOrNull;
    if (same != null) {
      _front(same);
      return same.done.future.then((v) => v as T?);
    }
    // the bar of open windows takes its room once the first one is there
    final free = _area.height - _top - (_list.isEmpty ? _tasks : 0);
    final w = math.min(size.width, _area.width);
    final h = math.min(size.height, free);
    final step = (_list.length % 6) * 28.0;
    final win = _Win(
      ++_next,
      title,
      key,
      builder,
      Rect.fromLTWH(
        ((_area.width - w) / 2 - step).clamp(0, math.max(0, _area.width - w)),
        _top + step.clamp(0, math.max(0, free - h)),
        w,
        h,
      ),
      _depth.depth,
    );
    _list.add(win);
    _changed();
    return win.done.future.then((v) => v as T?);
  }

  void _front(_Win w) {
    final moved = _list.last != w || w.minimised || w.depth != _depth.depth;
    w.minimised = false;
    w.depth = _depth.depth;
    if (_list.last != w) {
      _list.remove(w);
      _list.add(w);
    }
    if (!w.focus.hasFocus) w.focus.requestFocus();
    if (moved) _changed();
  }

  /// Brings the window holding [c] into view, before it asks a question.
  void reveal(BuildContext c) {
    final id = idOf(c);
    final w = _list.where((w) => w.id == id).firstOrNull;
    if (w != null) _front(w);
  }

  void _minimise(_Win w) {
    w.minimised = true;
    w.focus.unfocus();
    _changed();
  }

  void _remove(_Win w) {
    if (!_list.remove(w)) return;
    if (!w.done.isCompleted) w.done.complete(null);
    _changed();
    // the last window used takes the keyboard back
    final top = _list.where((w) => !w.minimised).lastOrNull;
    if (top != null) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => top.focus.requestFocus(),
      );
    }
  }

  void closeAll() {
    for (final w in List.of(_list)) {
      _remove(w);
    }
  }
}

/// Put around the app's navigator (in `MaterialApp.builder`).
class WindowLayer extends ConsumerStatefulWidget {
  const WindowLayer({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<WindowLayer> createState() => _LayerState();
}

class _LayerState extends ConsumerState<WindowLayer> {
  final windows = Windows.i;

  @override
  void initState() {
    super.initState();
    windows._list.clear();
    windows._next = 0;
    windows.addListener(_rebuild);
  }

  @override
  void dispose() {
    windows.removeListener(_rebuild);
    windows._active = false;
    windows._list.clear();
    windows.shortcuts = const {};
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = ref.watch(sessionProvider) != null;
    windows._active = signedIn;
    // signing out closes every window
    if (!signedIn && windows._list.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => windows.closeAll());
    }
    // without a session no window is built: its dialog would have no user
    final list = signedIn ? windows._list : const <_Win>[];
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) {
              windows._area = box.biggest;
              // each window keeps its place in the tree; the order paints it
              return Stack(
                children: [
                  Positioned.fill(child: widget.child),
                  for (final w in list) _place(w, box.biggest),
                  Positioned.fill(child: Overlay(key: windows._toasts)),
                ],
              );
            },
          ),
        ),
        if (signedIn && list.isNotEmpty) _taskbar(list),
      ],
    );
  }

  Widget _place(_Win w, Size area) {
    final covered = windows._depth.depth > w.depth;
    final shown = !w.minimised && !covered;
    final r = w.maximised
        ? const Offset(0, Windows._top) &
              Size(area.width, math.max(0, area.height - Windows._top))
        : w.rect;
    return Positioned(
      key: ValueKey(w.id),
      left: r.left,
      top: r.top,
      width: r.width,
      height: r.height,
      child: Offstage(
        offstage: !shown,
        child: TickerMode(
          enabled: shown,
          child: ExcludeFocus(excluding: !shown, child: _Frame(w, r.size)),
        ),
      ),
    );
  }

  Widget _taskbar(List<_Win> list) {
    final byAge = [...list]..sort((a, b) => a.id - b.id);
    return Material(
      color: C.surface,
      elevation: 8,
      child: SizedBox(
        height: Windows._tasks,
        width: double.infinity,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              for (final w in byAge)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: ChoiceChip(
                    key: ValueKey('task-${w.id}'),
                    label: Text(w.title),
                    selected: w == list.last && !w.minimised,
                    onSelected: (_) => w == list.last && !w.minimised
                        ? windows._minimise(w)
                        : windows._front(w),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Frame extends StatelessWidget {
  const _Frame(this.w, this.size);
  final _Win w;
  final Size size;

  static const _bar = 34.0;
  static const _min = Size(420, 320);

  Windows get windows => Windows.i;

  Widget _button(String name, String label, IconData icon, VoidCallback f) =>
      Semantics(
        label: label,
        button: true,
        child: InkWell(
          key: ValueKey('win-$name-${w.id}'),
          onTap: f,
          child: SizedBox(
            width: 40,
            height: _bar,
            child: Icon(icon, size: 18, color: Colors.white),
          ),
        ),
      );

  void _toggleMax() {
    w.maximised = !w.maximised;
    windows._changed();
  }

  void _drag(DragUpdateDetails d) {
    if (w.maximised) return;
    final area = windows._area;
    final r = w.rect.shift(d.delta);
    // some of the title bar always stays reachable
    w.rect =
        Offset(
          r.left.clamp(80 - r.width, math.max(0, area.width - 80)),
          r.top.clamp(0, math.max(0, area.height - _bar)),
        ) &
        r.size;
    windows._changed();
  }

  void _resize(DragUpdateDetails d) {
    final r = w.rect;
    // the handle is at the bottom left: the right edge stays where it is
    final width = math.max(_min.width, r.width - d.delta.dx);
    w.rect = Rect.fromLTWH(
      r.right - width,
      r.top,
      width,
      math.max(_min.height, r.height + d.delta.dy),
    );
    windows._changed();
  }

  @override
  Widget build(BuildContext context) {
    final body = Size(size.width, math.max(0, size.height - _bar));
    final media = MediaQuery.of(context);
    return _WinScope(
      w.id,
      child: Listener(
        onPointerDown: (_) => windows._front(w),
        child: Material(
          elevation: 16,
          color: C.surface,
          shape: const RoundedRectangleBorder(
            side: BorderSide(color: C.primary),
          ),
          clipBehavior: Clip.hardEdge,
          child: Stack(
            children: [
              Column(
                children: [
                  GestureDetector(
                    onPanUpdate: _drag,
                    child: Container(
                      height: _bar,
                      color: C.primary,
                      child: Row(
                        children: [
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              w.title,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          _button(
                            'min',
                            'تصغير',
                            Icons.minimize,
                            () => windows._minimise(w),
                          ),
                          _button(
                            'max',
                            w.maximised ? 'استعادة الحجم' : 'تكبير',
                            w.maximised ? Icons.filter_none : Icons.crop_square,
                            _toggleMax,
                          ),
                          _button(
                            'close',
                            'إغلاق النافذة',
                            Icons.close,
                            () => w.navigator.currentState?.maybePop(),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: MediaQuery(
                      data: media.copyWith(
                        size: body,
                        padding: EdgeInsets.zero,
                        viewInsets: EdgeInsets.zero,
                      ),
                      child: FocusScope(
                        node: w.focus,
                        child: CallbackShortcuts(
                          bindings: {
                            ...windows.shortcuts,
                            once(LogicalKeyboardKey.keyW, control: true): () =>
                                w.navigator.currentState?.maybePop(),
                          },
                          child: HeroControllerScope.none(child: _navigator()),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (!w.maximised)
                Positioned(
                  left: 0,
                  bottom: 0,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeDownLeft,
                    child: GestureDetector(
                      key: ValueKey('win-size-${w.id}'),
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: _resize,
                      child: const SizedBox(
                        width: 18,
                        height: 18,
                        child: Icon(Icons.south_west, size: 14, color: C.muted),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navigator() => Navigator(
    key: w.navigator,
    onGenerateInitialRoutes: (nav, _) {
      final route = DialogRoute<Object?>(
        context: nav.context,
        barrierColor: const Color(0x00000000),
        barrierDismissible: false,
        builder: w.builder,
      );
      // the result as soon as it closes; the window after it has faded out
      route.popped.then((v) {
        if (!w.done.isCompleted) w.done.complete(v);
      });
      route.completed.then((_) => windows._remove(w));
      return [
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => const SizedBox.expand(),
        ),
        route,
      ];
    },
  );
}
