import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});
  @override
  ConsumerState<LoginScreen> createState() => _S();
}

class _S extends ConsumerState<LoginScreen> {
  final u = TextEditingController(), p = TextEditingController();
  bool busy = false;
  String center = '';

  @override
  void initState() {
    super.initState();
    ref
        .read(servicesProvider)
        .accounting
        .setting('center_name')
        .then((v) => mounted ? setState(() => center = v) : null);
  }

  Future<void> _go() async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    await guard(context, () async {
      final s = await sv.auth.login(u.text, p.text);
      ref.read(sessionProvider.notifier).set(s);
    });
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SizedBox(
        width: 380,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.balance, size: 48, color: C.primary),
                gap(),
                const Text(
                  'ميزان',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: C.primary,
                  ),
                ),
                Text(
                  center.isEmpty ? 'نظام إدارة مواد البناء' : center,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: C.muted),
                ),
                gap(20),
                TF(u, 'اسم المستخدم', autofocus: true),
                gap(),
                TF(p, 'كلمة المرور', obscure: true, onSubmit: _go),
                gap(18),
                FilledButton(
                  onPressed: busy ? null : _go,
                  child: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('دخول'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
