import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/doc_preview.dart';
import '../reports/weekly.dart';
import 'monthly_chart.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  Future<Map<String, Object>> _load(WidgetRef ref) async {
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    final t = today();
    final base = await sv.accounting.baseCurrency();
    String per(List<DRow> rows, [String key = 'v']) => rows.isEmpty
        ? '0'
        // each currency on its own line, never added together
        : rows
              .map(
                (r) =>
                    '${fmtMoney(r[key] as int, r['cur'] as String)} ${r['cur']}',
              )
              .join('\n');
    final sales = await db.q(
      "SELECT currency_code cur, SUM(total) v FROM invoices WHERE doc_type='sale' AND status='posted' AND date=? GROUP BY currency_code",
      [t],
    );
    final purch = await db.q(
      "SELECT currency_code cur, SUM(total) v FROM invoices WHERE doc_type='purchase' AND status='posted' AND date=? GROUP BY currency_code",
      [t],
    );
    final returns = await db.q(
      "SELECT currency_code cur, SUM(total) v FROM invoices WHERE doc_type='sale_return' AND status='posted' AND date=? GROUP BY currency_code",
      [t],
    );
    final net = await db.q(
      "SELECT currency_code cur, SUM(CASE doc_type WHEN 'sale' THEN total ELSE -total END) v FROM invoices WHERE doc_type IN ('sale','sale_return') AND status='posted' AND date=? GROUP BY currency_code",
      [t],
    );
    final boxes = await db.q(
      "SELECT c.name,c.currency_code cur,COALESCE((SELECT SUM(debit_orig-credit_orig) FROM journal_lines WHERE cashbox_id=c.id),0) v FROM cashboxes c WHERE c.active=1 ORDER BY c.id",
    );
    final recv = await db.q(
      "SELECT currency_code cur, SUM(debit_orig-credit_orig) v FROM journal_lines WHERE account_id=(SELECT id FROM accounts WHERE code='1200') GROUP BY currency_code HAVING v<>0",
    );
    final pay = await db.q(
      "SELECT currency_code cur, SUM(credit_orig-debit_orig) v FROM journal_lines WHERE account_id=(SELECT id FROM accounts WHERE code='2100') GROUP BY currency_code HAVING v<>0",
    );
    final present = await db.scalarInt(
      "SELECT COUNT(*) FROM attendance WHERE date=? AND status<>'absent'",
      [t],
    );
    final emps = await db.scalarInt(
      'SELECT COUNT(*) FROM employees WHERE active=1',
    );
    final low = await db.q(
      "SELECT p.name,u.name unit,COALESCE(b.qty,0) qty,p.min_stock FROM products p JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE p.active=1 AND p.min_stock>0 AND COALESCE(b.qty,0)<=p.min_stock ORDER BY qty",
    );
    final stock = await db.q(
      "SELECT p.name,u.name unit,COALESCE(b.qty,0) qty FROM products p JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE p.active=1 ORDER BY p.code",
    );
    final ms = monthStart();
    // one source for the tile and the chart: entries dated in this month only
    final months = await monthlyFigures(sv, t);
    final adrift = await db.q(
      "SELECT p.name FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id WHERE MAX(0,-COALESCE(b.qty,0))<>(SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers l WHERE l.product_id=p.id AND l.status IN ('open','partial')) ORDER BY p.name",
    );
    final session = sv.session!;
    final trips = await db.scalarInt(
      "SELECT COALESCE(SUM(trips_count),0) FROM equipment_trips WHERE date=? AND stock_state<>'cancelled'",
      [t],
    );
    // cubic metres sold this month, less what came back
    final sold = await db.scalarInt(
      "SELECT COALESCE(SUM(CASE v.doc_type WHEN 'sale' THEN i.qty ELSE -i.qty END),0) FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id JOIN units u ON u.id=i.unit_id WHERE u.symbol='م³' AND v.doc_type IN ('sale','sale_return') AND v.status='posted' AND v.date BETWEEN ? AND ?",
      [ms, t],
    );
    final hours = await db.scalarInt(
      "SELECT COALESCE(SUM(r.hours),0) FROM equipment_rentals r WHERE r.date BETWEEN ? AND ? AND EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='rental' AND e.source_id=r.id) AND NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='rental' AND e.source_id=r.id AND e.kind='reversal')",
      [ms, t],
    );
    final stockValue = session.can('cost.view')
        ? await db.scalarInt(
            'SELECT COALESCE(SUM(value_base),0) FROM stock_balances',
          )
        : 0;
    final gross = session.canSeeProfit
        ? (await sv.profit.byProduct(
            from: ms,
            to: t,
          )).fold(0, (int a, r) => a + (r['profit'] as int))
        : 0;
    return {
      'returns': per(returns),
      'net': per(net),
      'trips': trips,
      'sold': sold,
      'hours': hours,
      'stockValue': stockValue,
      'gross': gross,
      'adrift': adrift.map((r) => r['name']).join('، '),
      'negCount': await sv.db.scalarInt(
        "SELECT COUNT(*) FROM negative_stock_layers WHERE status IN ('open','partial')",
      ),
      'base': base,
      'backupError': await sv.accounting.setting('backup_error', ''),
      'sales': per(sales),
      'purch': per(purch),
      'boxes': boxes,
      'recv': per(recv),
      'pay': per(pay),
      'present': present,
      'emps': emps,
      'low': low,
      'stock': stock,
      'profit': months.last.profit,
      'months': months,
      'provisional': (await sv.profit.costStatus(
        from: ms,
        to: today(),
      )).isNotEmpty,
    };
  }

  Widget _tile(
    String title,
    String value,
    IconData icon, {
    Color? color,
    VoidCallback? onTap,
  }) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: (color ?? C.accent).withValues(alpha: .12),
              child: Icon(icon, color: color ?? C.accent),
            ),
            gap(12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(color: C.muted, fontSize: 12),
                  ),
                  for (final line in value.split('\n'))
                    // part of an amount is a wrong amount
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        line,
                        // numbers read left to right; a phrase like
                        // '0 من 3' keeps the Arabic order
                        textDirection: RegExp('[\u0621-\u064A] ').hasMatch(line)
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: line.trimLeft().startsWith('-')
                              ? C.danger
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _tiles(
    WidgetRef ref,
    Session s,
    Map<String, Object> d,
    List<DRow> boxes,
  ) {
    // a tile leads only where the sidebar would
    VoidCallback? to(int section, String need, [int tab = -1]) => s.can(need)
        ? () => ref.read(navProvider.notifier).go(section, tab)
        : null;
    final sales = to(Sec.sales, 'sales:view');
    final stock = to(Sec.products, 'products:view');
    final gear = to(Sec.equipment, 'equipment:view');
    final month = d['provisional'] == true ? ' (مؤقتة)' : '';
    return [
      _tile(
        'مبيعات اليوم',
        d['sales'] as String,
        Icons.point_of_sale,
        color: C.success,
        onTap: sales,
      ),
      if (s.can('sales:view')) ...[
        _tile(
          'مرتجعات اليوم',
          d['returns'] as String,
          Icons.undo,
          color: C.danger,
          onTap: sales,
        ),
        _tile(
          'صافي مبيعات اليوم',
          d['net'] as String,
          Icons.functions,
          color: C.success,
          onTap: sales,
        ),
      ],
      _tile(
        'مشتريات اليوم',
        d['purch'] as String,
        Icons.shopping_cart_outlined,
        onTap: to(Sec.purchases, 'purchases:view'),
      ),
      for (final b in boxes)
        _tile(
          b['name'] as String,
          '${fmtMoney(b['v'] as int, b['cur'] as String)} ${b['cur']}',
          Icons.account_balance_wallet_outlined,
          color: C.primary,
          onTap: to(Sec.treasury, 'treasury:view'),
        ),
      _tile(
        'الديون لنا',
        d['recv'] as String,
        Icons.call_received,
        color: C.success,
        onTap: to(Sec.accounts, 'contacts:view'),
      ),
      _tile(
        'الديون علينا',
        d['pay'] as String,
        Icons.call_made,
        color: C.danger,
        onTap: to(Sec.accounts, 'contacts:view'),
      ),
      if (s.canSeeProfit) ...[
        _tile(
          'مجمل ربح الشهر$month (${d['base']})',
          Fx.money(d['gross'] as int),
          Icons.stacked_line_chart,
          color: C.success,
          onTap: to(Sec.reports, 'reports:view'),
        ),
        _tile(
          '${d['provisional'] == true ? 'أرباح الشهر (مؤقتة)' : 'أرباح الشهر'} (${d['base']})',
          Fx.money(d['profit'] as int),
          Icons.trending_up,
          color: C.success,
          onTap: to(Sec.reports, 'reports:view'),
        ),
      ],
      if (s.can('cost.view'))
        _tile(
          'قيمة المخزون (${d['base']})',
          Fx.money(d['stockValue'] as int),
          Icons.warehouse_outlined,
          color: C.primary,
          onTap: stock,
        ),
      _tile(
        'مواد تحت الحد الأدنى',
        '${(d['low'] as List<DRow>).length}',
        Icons.warning_amber_outlined,
        color: C.warning,
        onTap: stock,
      ),
      if (s.can('equipment:view')) ...[
        _tile(
          'نقلات اليوم',
          '${d['trips']}',
          Icons.local_shipping_outlined,
          onTap: gear,
        ),
        _tile(
          'ساعات التأجير هذا الشهر',
          Fx.qty(d['hours'] as int),
          Icons.construction,
          onTap: gear,
        ),
      ],
      if (s.can('sales:view'))
        _tile(
          'المباع بالمتر المكعب هذا الشهر',
          '${Fx.qty(d['sold'] as int)} م³',
          Icons.view_in_ar_outlined,
          onTap: sales,
        ),
      _tile(
        'العمال الحاضرون',
        '${d['present']} من ${d['emps']}',
        Icons.engineering_outlined,
        onTap: to(Sec.workers, 'employees:view'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(tickProvider);
    final s = ref.watch(sessionProvider)!;
    return AsyncBox<Map<String, Object>>(
      future: _load(ref),
      builder: (_, d) {
        final boxes = d['boxes'] as List<DRow>;
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if ((d['backupError'] as String).isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: C.danger.withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'فشل النسخ الاحتياطي التلقائي: ${d['backupError']}',
                    style: const TextStyle(color: C.danger),
                  ),
                ),
                gap(),
              ],
              if ((d['adrift'] as String).isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: C.danger.withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'رصيد المواد التالية لا يطابق مبيعاتها بالسالب: ${d['adrift']}. افتح الإعدادات ← سلامة النظام وراجعها قبل الاعتماد على تكلفتها وربحها.',
                    style: const TextStyle(color: C.danger),
                  ),
                ),
                gap(),
              ],
              if ((d['negCount'] as int) > 0) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: C.warning.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'توجد ${d['negCount']} عمليات بيع بالسالب بتكلفة مؤقتة بانتظار شراء يسوّيها (تقرير: المبيعات بالسالب غير المسوّاة).',
                  ),
                ),
                gap(),
              ],
              pageTitle(
                'لوحة القيادة - ${today()}',
                actions: [
                  if (ref
                      .read(servicesProvider)
                      .accounting
                      .session()
                      .allows('reports.financial'))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.summarize_outlined),
                      label: const Text('تقرير الأسبوع للشركاء'),
                      onPressed: () => guard(context, () async {
                        final week = workWeek(DateTime.now());
                        final doc = await weeklyDoc(
                          ref.read(servicesProvider),
                          week.from,
                          week.to,
                          center: ref.read(centerNameProvider) ?? '',
                        );
                        if (context.mounted) {
                          await showDocPreview(context, doc);
                        }
                      }),
                    ),
                ],
              ),
              LayoutBuilder(
                builder: (_, box) {
                  final across = (box.maxWidth ~/ 250).clamp(1, 6);
                  final width = (box.maxWidth - (across - 1) * 8) / across;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final t in _tiles(ref, s, d, boxes))
                        SizedBox(width: width, child: t),
                    ],
                  );
                },
              ),
              if (s.can('reports:view')) ...[
                gap(12),
                MonthlyChart(
                  months: d['months'] as List<MonthFigures>,
                  base: d['base'] as String,
                  showProfit: s.canSeeProfit,
                ),
              ],
              gap(12),
              SizedBox(
                height: 330,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'أرصدة المواد',
                            style: TextStyle(fontWeight: FontWeight.w800),
                          ),
                          gap(6),
                          Expanded(
                            child: DataGrid(
                              copyModule: 'inventory',
                              dense: true,
                              cols: const [
                                Col('المادة', 'name', flex: 2),
                                Col('الوحدة', 'unit'),
                                Col('الرصيد', 'qty', type: CT.qty),
                              ],
                              rows: d['stock'] as List<DRow>,
                            ),
                          ),
                        ],
                      ),
                    ),
                    gap(12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'تنبيهات نقص المواد',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: C.danger,
                            ),
                          ),
                          gap(6),
                          Expanded(
                            child: DataGrid(
                              copyModule: 'inventory',
                              dense: true,
                              empty:
                                  'لا توجد نواقص (تظهر المواد التي حُدّد لها حد أدنى)',
                              cols: const [
                                Col('المادة', 'name', flex: 2),
                                Col('الوحدة', 'unit'),
                                Col('الرصيد', 'qty', type: CT.qty),
                                Col('الحد الأدنى', 'min_stock', type: CT.qty),
                              ],
                              rows: d['low'] as List<DRow>,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
