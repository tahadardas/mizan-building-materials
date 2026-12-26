// One account of the chart to read a report for, with all that lies under it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/chart_service.dart';
import '../../core/widgets/fields.dart';

class AccountPicker extends ConsumerStatefulWidget {
  const AccountPicker(this.value, {super.key, required this.onChanged});

  /// A node code of the chart; empty for all of it.
  final String value;
  final ValueChanged<String> onChanged;

  @override
  ConsumerState<AccountPicker> createState() => _State();
}

class _State extends ConsumerState<AccountPicker> {
  List<Opt> options = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = ref.read(servicesProvider).db;
    final out = <Opt>[];
    void add(ChartNode n) {
      out.add(
        Opt(n.code, n.code.contains('-') ? n.name : '${n.code} • ${n.name}'),
      );
      n.children.forEach(add);
    }

    (await chartOfAccounts(db, '9999-12-31')).forEach(add);
    if (mounted) setState(() => options = out);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) => _load());
    return SizedBox(
      width: 280,
      child: Picker(
        label: 'الحساب (اتركه فارغاً للكل)',
        options: options,
        value: widget.value.isEmpty ? null : widget.value,
        onChanged: (o) => widget.onChanged('${o?.id ?? ''}'),
      ),
    );
  }
}
