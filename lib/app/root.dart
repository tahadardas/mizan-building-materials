import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../features/authentication/login_screen.dart';
import '../features/authentication/wizard_screen.dart';
import 'providers.dart';
import 'shell.dart';

class RootGate extends ConsumerWidget {
  const RootGate({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final first = ref.watch(firstRunProvider);
    final session = ref.watch(sessionProvider);
    if (first) return const WizardScreen();
    if (session == null) return const LoginScreen();
    return const Shell();
  }
}
