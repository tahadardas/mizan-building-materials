part of 'invoice_dialog.dart';

/// Totals and the balance of the other side.
extension _Footer on _S {
  Widget _totalsBar() {
    final filled = lines.where((l) => qtyOf(l.qty) > 0).toList();
    final perUnit = <String, int>{};
    for (final l in filled) {
      final u = l.units.where((o) => o.id == l.unitId).firstOrNull?.label;
      if (u != null) perUnit[u] = (perUnit[u] ?? 0) + qtyOf(l.qty);
    }
    Widget item(String label, String value, {bool big = false, Color? color}) =>
        Text.rich(
          TextSpan(
            text: '$label: ',
            style: const TextStyle(color: C.muted, fontSize: 13),
            children: [
              TextSpan(
                // isolated so a minus sign stays on its number
                text: '\u2068$value\u2069',
                style: TextStyle(
                  color: color ?? C.text,
                  fontSize: big ? 18 : 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        );
    final shipping = widget.docType == 'sale' && transportMode == 'separate';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      color: C.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 18,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              item('البنود', '${filled.length}'),
              for (final e in perUnit.entries) item(e.key, Fx.qty(e.value)),
              item('المجموع', fmtMoney(subtotal, cur)),
              item('الخصم', fmtMoney(discountV, cur)),
              if (shipping) item('النقل', fmtMoney(transportV, cur)),
              // the carrier is paid and owed apart from the supplier
              if (totals.freightExternal > 0) ...[
                item('أجرة الناقل', fmtMoney(totals.freightExternal, cur)),
                item('المدفوع للناقل', fmtMoney(totals.freightPaid, cur)),
                item('المتبقي للناقل', fmtMoney(totals.carrierRemaining, cur)),
              ],
              if (totals.freightInternal > 0)
                item('نقل داخلي', fmtMoney(totals.freightInternal, cur)),
              if (totals.materialCost != total)
                item(
                  'تكلفة المواد النهائية',
                  fmtMoney(totals.materialCost, cur),
                ),
              item(
                'الإجمالي',
                '${fmtMoney(total, cur)} $cur',
                big: true,
                color: C.primary,
              ),
              item('المدفوع', fmtMoney(paidV, cur)),
              item(
                'المتبقي',
                fmtMoney(remaining, cur),
                color: remaining > 0 ? C.danger : C.success,
              ),
            ],
          ),
          if (contactId != null && partyReady) _partyLine(),
        ],
      ),
    );
  }

  Widget _partyLine() {
    final sales = widget.docType.startsWith('sale');
    final delta = isReturn ? -remaining : remaining;
    final r = receivable + (sales ? delta : 0);
    final p = payable + (sales ? 0 : delta);
    // each account keeps its own side; they are never netted silently
    String side(int v, {required bool ours}) => v == 0
        ? 'لا يوجد رصيد'
        : '${fmtMoney(v.abs(), cur)} ${(v > 0) == ours ? 'لنا' : 'علينا'}';
    String party(int before, int now, int after, {required bool ours}) => [
      // shown apart only when later movements changed it
      if (before != now) 'بتاريخ الفاتورة ${side(before, ours: ours)}',
      'الحالي ${side(now, ours: ours)}',
      'المتوقع بعد الحفظ ${side(after, ours: ours)}',
    ].join('، ');
    return Text(
      [
        if (sales || receivable != 0)
          'كزبون: ${party(receivableAt, receivable, r, ours: true)}',
        if (!sales || payable != 0)
          'كمورد: ${party(payableAt, payable, p, ours: false)}',
        'العملة $cur',
      ].join('   •   '),
      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    );
  }
}
