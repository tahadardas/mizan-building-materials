import 'package:flutter/material.dart';

import '../../core/accounting/accounting_service.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import 'report_defs.dart';
import 'statements.dart';

/// The paper of a year: its results, then where the center stood at its end.
/// The profit carries into the next year by itself (the balance sheet shows it
/// under «سنوات سابقة»), so no closing entry is written.
Future<TableDoc> yearDoc(Services sv, int year) async {
  final r = await incomeStatement(
    sv,
    RParams(from: '$year-01-01', to: '$year-12-31'),
    expected: false,
  );
  final b = await balancesAt(sv, '$year-12-31');
  List<String> line(String name, [String value = '']) => [name, value];
  return TableDoc(
    module: 'reports',
    needs: const {'reports.financial'},
    title: 'إقفال السنة المالية $year',
    subtitle: await sv.accounting.setting('center_name'),
    headers: const ['البيان', 'المبلغ'],
    numeric: const {1},
    signatures: const ['المحاسب', 'المدير', 'الشركاء'],
    rows: [
      line('— قائمة الدخل —'),
      for (final row in r.rows) line(row.first, row.length > 1 ? row.last : ''),
      line('— الأصول —'),
      for (final e in b.assets.entries) line(e.key, Fx.money(e.value)),
      line('مجموع الأصول', Fx.money(b.totalAssets)),
      line('— الالتزامات وحقوق الملكية —'),
      for (final e in b.liabilities.entries) line(e.key, Fx.money(e.value)),
      for (final e in b.equity.entries) line(e.key, Fx.money(e.value)),
      line('المجموع', Fx.money(b.totalClaims)),
    ],
  );
}

/// Closes everything up to the last day of [year] and shows its paper.
Future<void> closeYear(BuildContext context, Services sv, int year) async {
  final end = '$year-12-31';
  if (!await confirm(
    context,
    'إقفال سنة $year؟ لن يمكن التسجيل أو التعديل بتاريخ حتى $end، ولا يمكن التراجع.',
  )) {
    return;
  }
  if (!context.mounted) return;
  await guard(context, () async {
    try {
      await sv.accounting.closePeriod(end);
    } on OpenBalancesException catch (e) {
      if (!context.mounted ||
          !await confirm(
            context,
            '${e.message}\n\nهل هذه الأرصدة صحيحة ومبررة؟ سيُسجَّل تأكيدك في سجل التدقيق.',
          )) {
        return;
      }
      await sv.accounting.closePeriod(end, acknowledgeOpen: true);
    }
    final doc = await yearDoc(sv, year);
    if (context.mounted) await showDocPreview(context, doc);
  });
}
