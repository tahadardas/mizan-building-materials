import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../app/view_memory.dart';

/// Page of tabs; honours a requested initial tab from the navigation state.
class TabsPage extends ConsumerStatefulWidget {
  const TabsPage({super.key, required this.section, required this.tabs});
  final int section;
  final List<(String, Widget)> tabs;
  @override
  ConsumerState<TabsPage> createState() => _S();
}

class _S extends ConsumerState<TabsPage> with TickerProviderStateMixin {
  late TabController _c;
  int _nonce = -1;

  @override
  void initState() {
    super.initState();
    final kept = Kept(ref, 'tabs:${widget.section}');
    final last = kept.get('tab', 0);
    _c = TabController(
      length: widget.tabs.length,
      vsync: this,
      initialIndex: last < widget.tabs.length ? last : 0,
    );
    _c.addListener(() => kept.set('tab', _c.index));
    HardwareKeyboard.instance.addHandler(_key);
  }

  /// Ctrl+Tab and Ctrl+Shift+Tab go round the tabs, unless a dialog is above.
  bool _key(KeyEvent e) {
    final keys = HardwareKeyboard.instance;
    if (e is! KeyDownEvent ||
        e.logicalKey != LogicalKeyboardKey.tab ||
        !keys.isControlPressed ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return false;
    }
    final n = widget.tabs.length;
    _c.animateTo((_c.index + (keys.isShiftPressed ? n - 1 : 1)) % n);
    return true;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(navProvider);
    if (nav.section == widget.section && nav.nonce != _nonce) {
      _nonce = nav.nonce;
      if (nav.tab >= 0 && nav.tab < widget.tabs.length) _c.index = nav.tab;
    }
    return Column(
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TabBar(
            controller: _c,
            isScrollable: true,
            // ten settings tabs have to fit a 1366 screen
            labelPadding: const EdgeInsets.symmetric(horizontal: 7),
            tabAlignment: TabAlignment.start,
            labelColor: C.primary,
            indicatorColor: C.secondary,
            labelStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontFamily: 'Cairo',
            ),
            tabs: [for (final t in widget.tabs) Tab(text: t.$1, height: 40)],
          ),
        ),
        const Divider(),
        Expanded(
          child: TabBarView(
            controller: _c,
            physics: const NeverScrollableScrollPhysics(),
            // the view clips at its edge: the room for a filter's floating
            // label has to be inside each page
            children: [
              for (final t in widget.tabs)
                Padding(padding: const EdgeInsets.only(top: 10), child: t.$2),
            ],
          ),
        ),
      ],
    );
  }
}
