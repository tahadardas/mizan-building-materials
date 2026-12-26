// The journal entry behind a document: which accounts of the chart it moved.
import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';

/// [ref] is «kind:id», the kinds being the journal's source types.
Future<void> showEntries(
  BuildContext context,
  WidgetRef ref,
  String doc,
) async {
  final sv = ref.read(servicesProvider);
  final parts = doc.split(':');
  if (parts.length != 2 || !(sv.session?.can('reports.financial') ?? false)) {
    toast(context, 'لا يمكن عرض قيد هذا المستند', error: true);
    return;
  }
  final base = await sv.accounting.baseCurrency();
  final lines = await sv.db.q(
    'SELECT e.entry_no,e.date,e.kind,a.code,a.name,COALESCE(c.name,x.name,w.name) sub,l.debit_base d,l.credit_base c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id LEFT JOIN contacts c ON c.id=l.contact_id LEFT JOIN cashboxes x ON x.id=l.cashbox_id LEFT JOIN employees w ON w.id=l.employee_id WHERE e.source_type=? AND e.source_id=? ORDER BY e.id,l.id',
    [parts[0], int.tryParse(parts[1]) ?? -1],
  );
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('القيد المحاسبي'),
      content: SizedBox(
        width: 760,
        height: 360,
        child: DataGrid(
          ruled: true,
          copyModule: 'reports',
          copyNeeds: const {'reports.financial'},
          empty: 'لا قيد لهذا المستند',
          cols: const [
            Col('القيد', 'no', flex: 2),
            Col('التاريخ', 'date', flex: 2),
            Col('الحساب', 'account', flex: 5),
            Col('مدين', 'd', flex: 2),
            Col('دائن', 'c', flex: 2),
          ],
          rows: [
            for (final l in lines)
              {
                'no':
                    '${l['entry_no']}${l['kind'] == 'reversal' ? ' (عكس)' : ''}',
                'date': l['date'],
                'account': bidi(
                  '${l['code']}  ${l['name']}${l['sub'] == null ? '' : ' / ${l['sub']}'}',
                ),
                'd': fmtMoney(l['d'] as int, base),
                'c': fmtMoney(l['c'] as int, base),
              },
          ],
        ),
      ),
      actions: [
        gap(),
        TextButton(style: Act.close.quiet, 
          onPressed: () => Navigator.pop(c),
          child: const Text('إغلاق'),
        ),
      ],
    ),
  );
}
