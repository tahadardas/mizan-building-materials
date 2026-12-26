import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/grid.dart';

const _states = {
  'pending': 'قيد الانتظار',
  'cleared': 'صُرف / حُصِّل',
  'bounced': 'مرتجع / ملغى',
  'cancelled': 'ملغى',
};

/// Cheques received and written, by due date.
class ChequesTab extends ConsumerWidget {
  const ChequesTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(tickProvider);
    final sv = ref.read(servicesProvider);
    void bump() => ref.read(tickProvider.notifier).bump();
    bool pending(DRow r) => r['state'] == 'pending';
    return AsyncBox<List<DRow>>(
      future: sv.cheques.list(),
      builder: (_, rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            children: [
              if (sv.session!.can('treasury.receipt'))
                FilledButton.icon(style: Act.add.filled, 
                  onPressed: () async {
                    if (await _add(context, ref, true)) bump();
                  },
                  icon: const Icon(Icons.south_west),
                  label: const Text('شيك من زبون'),
                ),
              if (sv.session!.can('treasury.payment'))
                FilledButton.tonalIcon(
                  onPressed: () async {
                    if (await _add(context, ref, false)) bump();
                  },
                  icon: const Icon(Icons.north_east),
                  label: const Text('شيك لمورد'),
                ),
            ],
          ),
          gap(),
          Expanded(
            child: DataGrid(
              copyModule: 'treasury',
              cols: [
                const Col('الاستحقاق', 'due'),
                Col(
                  'النوع',
                  'incoming',
                  fmt: (r) => r['incoming'] == 1 ? 'وارد' : 'صادر',
                ),
                const Col('الحساب', 'party', flex: 3),
                const Col('رقم الشيك', 'number'),
                const Col('المصرف', 'bank', flex: 2),
                const Col(
                  'المبلغ',
                  'amount',
                  type: CT.money,
                  curKey: 'currency_code',
                ),
                const Col('العملة', 'currency_code'),
                Col('الحالة', 'state', fmt: (r) => _states[r['state']] ?? ''),
              ],
              rows: rows,
              empty: 'لا شيكات مسجلة',
              menu: [
                MenuAct(
                  'تحصيل / صرف',
                  (r) async {
                    if (await _clear(context, ref, r)) bump();
                  },
                  icon: Icons.check_circle_outline,
                  when: pending,
                ),
                MenuAct(
                  'ارتجاع / إلغاء',
                  (r) async {
                    if (!await confirm(
                      context,
                      'ارتجاع الشيك ${r['number']}؟ الشيك الوارد يعود ديناً على صاحبه.',
                    )) {
                      return;
                    }
                    if (!context.mounted) return;
                    await guard(context, () async {
                      await sv.cheques.bounce(r['id'] as int, today());
                      bump();
                    });
                  },
                  icon: Icons.undo,
                  when: pending,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _add(BuildContext context, WidgetRef ref, bool incoming) async {
    final sv = ref.read(servicesProvider);
    final parties = await sv.db.q(
      'SELECT id,name FROM contacts WHERE active=1 AND ${incoming ? 'is_customer' : 'is_supplier'}=1 ORDER BY name',
    );
    final curs = await sv.db.q(
      'SELECT code FROM currencies WHERE active=1 ORDER BY is_base DESC',
    );
    final base = await sv.accounting.baseCurrency();
    final number = TextEditingController(),
        bank = TextEditingController(),
        amount = TextEditingController(),
        rate = TextEditingController(),
        date = TextEditingController(text: today()),
        due = TextEditingController(text: today());
    var cur = curs.first['code'] as String;
    int? party;
    if (!context.mounted) return false;
    return formDialog(
      context,
      incoming ? 'شيك من زبون' : 'شيك لمورد',
      (set) => [
        Picker(
          label: incoming ? 'الزبون' : 'المورد',
          options: [for (final p in parties) Opt(p['id']!, '${p['name']}')],
          value: party,
          onChanged: (o) => party = o?.id as int?,
        ),
        DD(
          label: 'العملة',
          options: [for (final c in curs) Opt(c['code']!, c['code'] as String)],
          value: cur,
          onChanged: (v) => set(() => cur = v as String),
        ),
        TF(amount, 'المبلغ ($cur)', num: true),
        if (cur != base) TF(rate, 'سعر الصرف', num: true),
        TF(number, 'رقم الشيك'),
        TF(bank, 'المصرف'),
        DateF(date, incoming ? 'تاريخ الاستلام' : 'تاريخ التسليم'),
        DateF(due, 'تاريخ الاستحقاق'),
      ],
      () async {
        if (party == null) throw AppException('حدد صاحب الشيك');
        await sv.cheques.add(
          incoming: incoming,
          contactId: party!,
          currency: cur,
          amount: moneyOf(amount),
          rate: cur == base ? 10000000000 : rateOf(rate),
          date: date.text.trim(),
          due: due.text.trim(),
          number: number.text,
          bank: bank.text,
        );
      },
    );
  }

  Future<bool> _clear(BuildContext context, WidgetRef ref, DRow r) async {
    final sv = ref.read(servicesProvider);
    final cur = r['currency_code'] as String;
    final boxes = await sv.db.q(
      "SELECT id,name FROM cashboxes WHERE active=1 AND currency_code=? AND name NOT LIKE 'شيكات برسم%' ORDER BY id",
      [cur],
    );
    final date = TextEditingController(text: today());
    int? box = boxes.firstOrNull?['id'] as int?;
    if (!context.mounted) return false;
    return formDialog(
      context,
      r['incoming'] == 1 ? 'تحصيل الشيك' : 'صرف الشيك',
      (set) => [
        DD(
          label: 'الصندوق أو الحساب المصرفي',
          options: [for (final b in boxes) Opt(b['id']!, '${b['name']}')],
          value: box,
          onChanged: (v) => set(() => box = v as int),
        ),
        DateF(date, 'التاريخ'),
      ],
      () async {
        if (box == null) throw AppException('لا صندوق بعملة الشيك');
        await sv.cheques.clear(r['id'] as int, box!, date.text.trim());
      },
    );
  }
}
