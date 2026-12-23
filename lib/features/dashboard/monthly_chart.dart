import '../../core/accounting/internal_freight.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/fields.dart';

/// One month's sales and net profit, in the base currency at money scale.
class MonthFigures {
  const MonthFigures(this.month, this.sales, this.profit);
  final String month; // YYYY-MM
  final int sales, profit;
}

/// The twelve months ending with [today]'s, the empty ones included.
Future<List<MonthFigures>> monthlyFigures(Services sv, String today) async {
  final y = int.parse(today.substring(0, 4));
  final m = int.parse(today.substring(5, 7));
  final months = [
    for (var i = 11; i >= 0; i--)
      DateTime(y, m - i).toIso8601String().substring(0, 7),
  ];
  final rows = await sv.db.q(
    "SELECT substr(e.date,1,7) m, COALESCE(SUM(CASE WHEN a.code='4100' THEN l.credit_base-l.debit_base END),0) sales, SUM(l.credit_base-l.debit_base) profit FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense') AND e.date BETWEEN ? AND ? GROUP BY 1",
    ['${months.first}-01', '${months.last}-31'],
  );
  final by = {for (final r in rows) r['m'] as String: r};
  // own-truck charges count in the month their goods are sold
  final held = [
    for (final k in [
      DateTime(y, m - 12).toIso8601String().substring(0, 7),
      ...months,
    ])
      await unrealizedFreight(sv.db, '$k-31'),
  ];
  return [
    for (final (i, k) in months.indexed)
      MonthFigures(
        k,
        by[k]?['sales'] as int? ?? 0,
        (by[k]?['profit'] as int? ?? 0) - (held[i + 1] - held[i]),
      ),
  ];
}

// checked for colour-blind separation and contrast on white
const _salesColor = Color(0xFF2A78D6);
const _profitColor = Color(0xFFEB6834);

String _short(double v) {
  final a = v.abs();
  if (a >= 1e9) return '${(v / 1e9).toStringAsFixed(1)} مليار';
  if (a >= 1e6) return '${(v / 1e6).toStringAsFixed(1)} مليون';
  if (a >= 1e3) return '${(v / 1e3).toStringAsFixed(0)} ألف';
  return v.toStringAsFixed(0);
}

class MonthlyChart extends StatelessWidget {
  const MonthlyChart({
    super.key,
    required this.months,
    required this.base,
    required this.showProfit,
  });
  final List<MonthFigures> months;
  final String base;
  final bool showProfit;

  Widget _key(Color c, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 12, height: 12, color: c),
      gap(6),
      Text(text, style: const TextStyle(fontSize: 12, color: C.text)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final moved = [
      for (final m in months)
        if (m.sales != 0 || (showProfit && m.profit != 0)) m,
    ];
    final title = showProfit
        ? 'المبيعات وصافي الربح في آخر 12 شهراً ($base)'
        : 'المبيعات في آخر 12 شهراً ($base)';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
            gap(8),
            if (moved.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    'تظهر الرسوم بعد تسجيل أول فاتورة بيع',
                    style: TextStyle(color: C.muted),
                  ),
                ),
              )
            else ...[
              if (showProfit)
                Wrap(
                  spacing: 18,
                  children: [
                    _key(_salesColor, 'المبيعات'),
                    _key(_profitColor, 'صافي الربح'),
                  ],
                ),
              gap(8),
              SizedBox(height: 220, child: _chart()),
              gap(8),
              _table(moved),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chart() {
    // Arabic reads right to left: the newest month is on the left
    final shown = months.reversed.toList();
    double v(int x) => x / Fx.mScale;
    BarChartRodData rod(int value, Color color) => BarChartRodData(
      toY: v(value),
      color: color,
      width: 10,
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(value >= 0 ? 4 : 0),
        bottom: Radius.circular(value < 0 ? 4 : 0),
      ),
    );
    const none = AxisTitles(sideTitles: SideTitles(showTitles: false));
    Widget label(String s) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(s, style: const TextStyle(fontSize: 11, color: C.muted)),
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: BarChart(
        BarChartData(
          alignment: BarChartAlignment.spaceAround,
          gridData: FlGridData(
            drawVerticalLine: false,
            getDrawingHorizontalLine: (_) =>
                const FlLine(color: C.line, strokeWidth: 1),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: none,
            leftTitles: none,
            rightTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 72,
                // the top value would be printed over the grid line below it
                maxIncluded: false,
                getTitlesWidget: (x, _) => Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(
                    _short(x),
                    textDirection: TextDirection.rtl,
                    style: const TextStyle(fontSize: 11, color: C.muted),
                  ),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                getTitlesWidget: (x, _) =>
                    label(shown[x.toInt()].month.substring(5)),
              ),
            ),
          ),
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipColor: (_) => C.primary,
              fitInsideHorizontally: true,
              fitInsideVertically: true,
              getTooltipItem: (g, _, _, i) {
                final m = shown[g.x];
                return BarTooltipItem(
                  '${m.month}\n${i == 0 ? 'المبيعات' : 'صافي الربح'}: ${Fx.money(i == 0 ? m.sales : m.profit)}',
                  const TextStyle(color: Colors.white, fontSize: 12),
                  textDirection: TextDirection.rtl,
                );
              },
            ),
          ),
          barGroups: [
            for (var i = 0; i < shown.length; i++)
              BarChartGroupData(
                x: i,
                barsSpace: 2,
                barRods: [
                  rod(shown[i].sales, _salesColor),
                  if (showProfit) rod(shown[i].profit, _profitColor),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// The exact figures, newest first: nothing is told by the bars alone.
  Widget _table(List<MonthFigures> moved) {
    Widget cell(String s, {bool head = false, bool number = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Text(
        s,
        textDirection: number ? TextDirection.ltr : null,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12,
          fontWeight: head ? FontWeight.w800 : FontWeight.w400,
          color: number && s.startsWith('-') ? C.danger : C.text,
        ),
      ),
    );
    return Table(
      border: const TableBorder(horizontalInside: BorderSide(color: C.line)),
      children: [
        TableRow(
          children: [
            cell('الشهر', head: true),
            cell('المبيعات', head: true),
            if (showProfit) cell('صافي الربح', head: true),
          ],
        ),
        for (final m in moved.reversed)
          TableRow(
            children: [
              cell(m.month, number: true),
              cell(Fx.money(m.sales), number: true),
              if (showProfit) cell(Fx.money(m.profit), number: true),
            ],
          ),
      ],
    );
  }
}
