import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/reason_dialog.dart';

/// The machines that wear out, and the button that writes their months.
class DepreciationTab extends ConsumerWidget {
  const DepreciationTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(tickProvider);
    final sv = ref.read(servicesProvider);
    final can = sv.session!.can('equipment:edit');
    void bump() => ref.read(tickProvider.notifier).bump();
    return AsyncBox<List<DRow>>(
      future: sv.depreciation.assets(),
      builder: (_, rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (can)
            Wrap(
              spacing: 12,
              children: [
                FilledButton.icon(
                  style: Act.add.filled,
                  onPressed: () async {
                    if (await _add(context, ref)) bump();
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('جدول إهلاك لآلية'),
                ),
                OutlinedButton.icon(
                  onPressed: () => guard(context, () async {
                    final r = await sv.depreciation.run(today());
                    bump();
                    if (context.mounted) {
                      toast(
                        context,
                        r.written == 0
                            ? 'لا أشهر مستحقة'
                            : 'سُجّل ${r.written} شهر${r.late > 0 ? '، منها ${r.late} عن فترة مقفلة رُحّلت في أول فترة مفتوحة' : ''}',
                      );
                    }
                  }),
                  icon: const Icon(Icons.playlist_add_check),
                  label: const Text('سجّل الإهلاك المستحق'),
                ),
              ],
            ),
          gap(),
          Expanded(
            child: DataGrid(
              copyModule: 'equipment',
              cols: const [
                Col('الآلية', 'name', flex: 3),
                Col('القيمة', 'cost', type: CT.money),
                Col('قيمة الخردة', 'salvage', type: CT.money),
                Col('العمر (شهر)', 'months'),
                Col('من تاريخ', 'start'),
                Col('المُهلَك حتى الآن', 'done', type: CT.money),
              ],
              rows: rows,
              empty: 'لا جداول إهلاك؛ بدونها يظهر الربح أعلى من الحقيقي',
              menu: [
                if (can)
                  MenuAct('إلغاء الجدول', (r) async {
                    final reason = await askReason(
                      context,
                      title: 'إلغاء جدول إهلاك ${r['name']}',
                      message: 'تُعكس أشهر الفترة المفتوحة.',
                    );
                    if (reason == null || !context.mounted) return;
                    await guard(context, () async {
                      await sv.depreciation.cancel(
                        r['id'] as int,
                        reason: reason,
                      );
                      bump();
                    });
                  }, icon: Icons.delete_outline),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _add(BuildContext context, WidgetRef ref) async {
    final sv = ref.read(servicesProvider);
    final machines = await sv.db.q(
      'SELECT id,name FROM equipment WHERE active=1 ORDER BY name',
    );
    final cost = TextEditingController(),
        salvage = TextEditingController(text: '0'),
        years = TextEditingController(text: '5'),
        start = TextEditingController(text: today());
    int? machine;
    var add = true;
    final base = await sv.accounting.baseCurrency();
    if (!context.mounted) return false;
    return formDialog(
      context,
      'جدول إهلاك',
      (set) => [
        Picker(
          label: 'الآلية',
          options: [for (final m in machines) Opt(m['id']!, '${m['name']}')],
          value: machine,
          onChanged: (o) => machine = o?.id as int?,
        ),
        TF(cost, 'قيمة الآلية ($base)', num: true),
        TF(salvage, 'قيمتها خردة في آخر عمرها ($base)', num: true),
        TF(years, 'العمر الإنتاجي بالسنوات', num: true),
        DateF(start, 'يبدأ الإهلاك من'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('أضف قيمتها إلى الأصول (كانت مملوكة من قبل)'),
          subtitle: const Text('أطفئه إن كان شراؤها مسجلاً في الدفاتر.'),
          value: add,
          onChanged: (v) => set(() => add = v),
        ),
      ],
      () async {
        if (machine == null) throw AppException('حدد الآلية');
        await sv.depreciation.setUp(
          equipmentId: machine!,
          cost: moneyOf(cost),
          salvage: moneyOf(salvage),
          months: ((double.tryParse(years.text.trim()) ?? 0) * 12).round(),
          start: start.text.trim(),
          addAsset: add,
        );
      },
    );
  }
}
