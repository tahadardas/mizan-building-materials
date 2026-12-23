// The recycle bin: every deleted invoice and voucher, as it was, with who
// deleted it and when.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';

const _invoiceTypes = {
  'sale': 'فاتورة مبيعات',
  'purchase': 'فاتورة مشتريات',
  'sale_return': 'مرتجع مبيعات',
  'purchase_return': 'مرتجع مشتريات',
};

const _otherTypes = {
  'trip': 'نقلة',
  'rental': 'تأجير آلية',
  'equip_exp': 'مصروف آلية',
  'payroll': 'كشف أجور',
  'custody': 'عهدة',
  'stock_count': 'جرد',
};

/// Deleted documents, newest first.
Future<List<DRow>> deletedDocuments(Services sv) async {
  final rows = await sv.db.q(
    "SELECT a.ts,a.entity,a.old_data,u.username FROM audit_logs a LEFT JOIN users u ON u.id=a.user_id WHERE a.act='delete' AND a.entity IN ('invoice','voucher','trip','rental','equip_exp','payroll','custody','stock_count') ORDER BY a.id DESC",
  );
  final names = {
    for (final r in await sv.db.q('SELECT id,name FROM contacts'))
      r['id']: '${r['name']}',
  };
  return [
    for (final r in rows)
      () {
        final o = jsonDecode('${r['old_data']}') as Map<String, dynamic>;
        final invoice = r['entity'] == 'invoice';
        final money =
            (o['total'] ?? o['amount'] ?? o['net'] ?? o['trip_cost']) as int?;
        return <String, Object?>{
          'kind':
              _otherTypes[r['entity']] ??
              (invoice
                  ? _invoiceTypes[o['doc_type']] ?? 'فاتورة'
                  : typeLabel('${o['voucher_type']}')),
          'no': o['number'] == null ? '' : '${o['fiscal_year']}-${o['number']}',
          'date': '${o['date'] ?? o['end_date']}',
          'party': names[o['contact_id']] ?? '',
          'amount':
              '${Fx.money(money ?? 0)} ${o['currency_code'] ?? o['currency'] ?? ''}',
          'at': '${r['ts']}'.replaceFirst('T', '  ').split('.').first,
          'by': '${r['username'] ?? '—'}',
        };
      }(),
  ];
}

class RecycleBin extends ConsumerWidget {
  const RecycleBin({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(tickProvider);
    return AsyncBox<List<DRow>>(
      future: deletedDocuments(ref.read(servicesProvider)),
      builder: (_, rows) => DataGrid(
        empty: 'سلة المحذوفات فارغة',
        cols: const [
          Col('المستند', 'kind', flex: 2),
          Col('الرقم', 'no'),
          Col('تاريخه', 'date'),
          Col('الطرف', 'party', flex: 2),
          Col('المبلغ', 'amount', flex: 2),
          Col('حُذف في', 'at', flex: 2),
          Col('بواسطة', 'by'),
        ],
        rows: rows,
      ),
    );
  }
}
