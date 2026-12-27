// Every movement of one account, with its running balance.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/view_memory.dart';
import 'package:flutter/material.dart';

import '../../app/actions.dart';
import '../../core/accounting/chart_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/grid.dart';

Future<void> showAccountLedger(
  BuildContext context,
  Services sv,
  String code,
  String title,
  String base,
) async {
  Future<List<LedgerLine>> read(bool undone) async => (await ledgerOf(
    sv.db,
    ('a.code=?', [code]),
    '0000-01-01',
    '9999-12-31',
    undone: undone,
  )).$2;
  final live = await read(false), all = await read(true);
  if (!context.mounted) return;
  // a partner's account is owed to them when it leans to credit
  String side(int v) => v == 0
      ? fmtMoney(0, base)
      : '${fmtMoney(v.abs(), base)} ${v < 0 ? 'له' : 'عليه'}';
  await showDialog<void>(
    context: context,
    builder: (c) => Consumer(
      builder: (c, ref, _) => StatefulBuilder(
        builder: (c, set) {
          final lines = undoneShown(ref) ? all : live;
          return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 820,
        height: 420,
        child: DataGrid(
          ruled: true,
          empty: 'لا توجد حركات على هذا الحساب',
          cols: const [
            Col('التاريخ', 'date', flex: 2),
            Col('المستند', 'doc', flex: 2),
            Col('البيان', 'text', flex: 5),
            Col('له (دائن)', 'c', flex: 2, type: CT.int_),
            Col('عليه (مدين)', 'd', flex: 2, type: CT.int_),
            Col('الرصيد', 'b', flex: 3, type: CT.int_),
          ],
          rows: [
            for (final l in lines)
              {
                'date': l.row['date'],
                'doc': typeLabel('${l.row['st']}'),
                'text': l.row['description'] ?? '',
                'c': l.credit == 0 ? '' : fmtMoney(l.credit, base),
                'd': l.debit == 0 ? '' : fmtMoney(l.debit, base),
                'b': side(l.balance),
              },
          ],
        ),
      ),
      actions: [
        UndoneChip(onChanged: () => set(() {})),
        TextButton(
          style: Act.close.quiet,
          onPressed: () => Navigator.pop(c),
          child: const Text('إغلاق'),
        ),
      ],
    );
        },
      ),
    ),
  );
}
