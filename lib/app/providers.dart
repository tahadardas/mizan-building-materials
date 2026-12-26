import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/permissions/permissions.dart';
import '../core/services.dart';

final servicesProvider = Provider<Services>(
  (_) => throw UnimplementedError('override in main'),
);

class SessionNotifier extends Notifier<Session?> {
  @override
  Session? build() => null;
  void set(Session? s) {
    ref.read(servicesProvider).session = s;
    state = s;
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, Session?>(
  SessionNotifier.new,
);

/// Bumped after any posting so dashboards/lists reload.
class TickNotifier extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final tickProvider = NotifierProvider<TickNotifier, int>(TickNotifier.new);

/// The business's name from the settings; null until the app has read it.
final centerNameProvider = NotifierProvider<CenterNameNotifier, String?>(
  CenterNameNotifier.new,
);

class CenterNameNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String v) => state = v;
}

/// First-run flag.
final firstRunProvider = NotifierProvider<FirstRunNotifier, bool>(
  FirstRunNotifier.new,
);

class FirstRunNotifier extends Notifier<bool> {
  @override
  bool build() => true;
  void set(bool v) => state = v;
}

typedef NavState = ({int section, int tab, int nonce});

class NavNotifier extends Notifier<NavState> {
  @override
  NavState build() => (section: 0, tab: 0, nonce: 0);

  /// Without a [tab] the section reopens on the one it was left on.
  void go(int section, [int tab = -1]) =>
      state = (section: section, tab: tab, nonce: state.nonce + 1);
}

final navProvider = NotifierProvider<NavNotifier, NavState>(NavNotifier.new);

/// Section indexes
class Sec {
  static const home = 0,
      products = 1,
      sales = 2,
      purchases = 3,
      accounts = 4,
      treasury = 5,
      accounting = 6,
      workers = 7,
      equipment = 8,
      reports = 9,
      settings = 10;
}
