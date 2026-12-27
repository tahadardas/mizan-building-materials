import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/settlement.dart';
import '../../core/fixed.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/windows.dart';

/// Set-off, forgiveness or write-off of a debt: no cashbox is touched.
Future<bool> showSettlementDialog(BuildContext context, {int? editId}) async {
  final box = ProviderScope.containerOf(context);
  context = Windows.i.stable(context);
  final sv = box.read(servicesProvider);
  final parties = await sv.db.q(
    'SELECT id,name,is_customer,is_supplier FROM contacts WHERE active=1 ORDER BY name',
  );
  final curs = [
    for (final r in await sv.db.q(
      'SELECT code FROM currencies WHERE active=1 ORDER BY is_base DESC',
    ))
      r['code'] as String,
  ];
  final date = TextEditingController(text: today()),
      amount = TextEditingController(),
      desc = TextEditingController();
  var kind = Settle.allowance;
  var cur = curs.first;
  int? contact;
  DRow? old;
  var owes = '';
  if (editId != null) {
    old = await sv.db.q1('SELECT * FROM vouchers WHERE id=?', [editId]);
    if (old == null) return false;
    kind = Settle.of(old['direction'] as int);
    cur = old['currency_code'] as String;
    contact = old['contact_id'] as int?;
    date.text = old['date'] as String;
    amount.text = Fx.fmt(
      old['amount'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    desc.text = old['description'] == kind.label
        ? ''
        : '${old['description'] ?? ''}';
  }

  Future<void> balances() async {
    final c = contact;
    if (c == null) {
      owes = '';
      return;
    }
    final ours = await sv.settlement.owed('1200', c, cur);
    final theirs = await sv.settlement.owed('2100', c, cur);
    owes =
        'لنا عليه: ${fmtMoney(ours, cur)} $cur   |   له علينا: ${fmtMoney(theirs, cur)} $cur';
  }

  await balances();
  if (!context.mounted) return false;
  final reason = TextEditingController();
  return formDialog(
    context,
    editId == null ? 'تسوية ذمة بلا صندوق' : 'تعديل تسوية ذمة',
    window: true,
    windowKey: editId == null ? null : 'voucher:$editId',
    (set) {
      void again() => balances().then((_) => set(() {}));
      return [
        if (editId != null) ReasonField(reason),
        DD(
          label: 'نوع التسوية',
          options: [for (final k in Settle.values) Opt(k, k.label)],
          value: kind,
          onChanged: (v) => set(() {
            kind = v as Settle;
            contact = null;
            owes = '';
          }),
        ),
        Picker(
          key: ValueKey(kind.customer),
          label: kind.customer ? 'الزبون' : 'المورد',
          options: [
            for (final p in parties)
              if (p[kind.customer ? 'is_customer' : 'is_supplier'] == 1)
                Opt(p['id']!, '${p['name']}'),
          ],
          value: contact,
          onChanged: (o) {
            contact = o?.id as int?;
            again();
          },
        ),
        DD(
          label: 'العملة',
          options: [for (final c in curs) Opt(c, c)],
          value: cur,
          onChanged: (v) {
            cur = v as String;
            again();
          },
        ),
        if (owes.isNotEmpty) Text(owes),
        TF(amount, 'المبلغ ($cur)', num: true),
        DateF(date, 'التاريخ'),
        TF(desc, 'البيان (اختياري)', lines: 2),
      ];
    },
    () async {
      if (contact == null) throw AppException('حدد صاحب الحساب');
      Future<int> create() => sv.settlement.create(
        kind: kind,
        date: date.text.trim(),
        contactId: contact!,
        currency: cur,
        amount: moneyOf(amount),
        description: desc.text,
      );
      if (editId == null) {
        await create();
      } else {
        await sv.settlement.replace(
          editId,
          () => sv.treasury.cancel(
            editId,
            'تعديل: ${reason.text}',
            reverseDate: old!['date'] as String,
            checkCash: false,
          ),
          create,
          reason: reason.text,
        );
      }
      box.read(tickProvider.notifier).bump();
    },
  );
}
