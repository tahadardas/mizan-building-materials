import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';

Services _sv(BuildContext c) =>
    ProviderScope.containerOf(c).read(servicesProvider);
void _bump(BuildContext c) =>
    ProviderScope.containerOf(c).read(tickProvider.notifier).bump();

Future<List<Opt>> _opts(Services sv, String sql) async =>
    (await sv.db.q(sql)).map((r) => Opt(r['v']!, '${r['l']}', r['x'])).toList();

Future<bool> showTripDialog(BuildContext context, {int? editId}) async {
  final sv = _sv(context);
  final eq = await _opts(
    sv,
    'SELECT id v, name l FROM equipment WHERE active=1 ORDER BY id',
  );
  final prods = await _opts(
    sv,
    'SELECT id v, name l FROM products WHERE active=1 ORDER BY name',
  );
  final curs = await _opts(
    sv,
    'SELECT code v, code l FROM currencies WHERE active=1',
  );
  final buys = await _opts(
    sv,
    "SELECT id v, 'فاتورة شراء ' || fiscal_year || '-' || number || ' (' || date || ')' l FROM invoices WHERE doc_type='purchase' AND status<>'cancelled' ORDER BY id DESC LIMIT 200",
  );
  final sells = await _opts(
    sv,
    "SELECT id v, 'فاتورة بيع ' || fiscal_year || '-' || number || ' (' || date || ')' l FROM invoices WHERE doc_type='sale' AND status<>'cancelled' ORDER BY id DESC LIMIT 200",
  );
  final date = TextEditingController(text: today()),
      quarry = TextEditingController(),
      count = TextEditingController(text: '1'),
      qty = TextEditingController(),
      cost = TextEditingController(),
      driver = TextEditingController(),
      notes = TextEditingController();
  int? e =
          eq.where((o) => o.label.contains('التريلا')).firstOrNull?.id
              as int? ??
          (eq.firstOrNull?.id as int?),
      p,
      pInv,
      sInv;
  String kind = 'inbound', cur = await sv.accounting.baseCurrency();
  if (editId != null) {
    final o = (await sv.db.q1('SELECT * FROM equipment_trips WHERE id=?', [
      editId,
    ]))!;
    e = o['equipment_id'] as int?;
    date.text = o['date'] as String;
    kind = o['kind'] as String;
    quarry.text = (o['quarry'] as String?) ?? '';
    p = o['product_id'] as int?;
    count.text = '${o['trips_count']}';
    qty.text = Fx.fmt(
      o['qty_actual'] as int,
      Fx.qScale,
      trim: true,
    ).replaceAll(',', '');
    cost.text = Fx.fmt(
      o['trip_cost'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    cur = (o['currency_code'] as String?) ?? cur;
    driver.text = (o['driver'] as String?) ?? '';
    pInv = o['purchase_invoice_id'] as int?;
    sInv = o['sale_invoice_id'] as int?;
    notes.text = (o['notes'] as String?) ?? '';
  }
  if (!context.mounted) return false;
  return formDialog(
    context,
    editId == null ? 'تسجيل نقلة' : 'تعديل نقلة',
    (set) => [
      Row(
        children: [
          Expanded(
            child: DD(
              label: 'الآلية',
              options: eq,
              value: e,
              onChanged: (v) => set(() {
                e = v as int?;
                kind =
                    (eq.firstWhere((o) => o.id == e).label.contains('الجرار'))
                    ? 'outbound'
                    : 'inbound';
              }),
            ),
          ),
          gap(),
          Expanded(child: DateF(date, 'التاريخ')),
        ],
      ),
      DD(
        label: 'نوع النقلة',
        options: const [
          Opt('inbound', 'من المقلع إلى المركز (شراء)'),
          Opt('outbound', 'من المركز إلى الزبون (بيع)'),
        ],
        value: kind,
        onChanged: (v) => set(() => kind = v as String),
      ),
      if (kind == 'inbound') TF(quarry, 'المقلع'),
      Picker(
        label: 'المادة',
        options: prods,
        value: p,
        onChanged: (o) => p = o?.id as int?,
      ),
      Row(
        children: [
          Expanded(child: TF(count, 'عدد النقلات', num: true)),
          gap(),
          Expanded(
            child: TF(
              qty,
              'الكمية الفعلية (بوحدة المخزون الأساسية)',
              num: true,
            ),
          ),
        ],
      ),
      Row(
        children: [
          Expanded(child: TF(cost, 'تكلفة النقلة الواحدة', num: true)),
          gap(),
          SizedBox(
            width: 110,
            child: DD(
              label: 'العملة',
              options: curs,
              value: cur,
              onChanged: (v) => set(() => cur = v as String),
            ),
          ),
        ],
      ),
      TF(driver, 'السائق'),
      if (kind == 'inbound')
        DD(
          label:
              'فاتورة الشراء المرتبطة (اتركها فارغة لإدخال الكمية للمخزون الآن)',
          options: buys,
          value: pInv,
          allowNone: true,
          onChanged: (v) => set(() => pInv = v as int?),
        )
      else
        DD(
          label: 'فاتورة البيع المرتبطة',
          options: sells,
          value: sInv,
          allowNone: true,
          onChanged: (v) => set(() => sInv = v as int?),
        ),
      TF(notes, 'ملاحظات'),
    ],
    () async {
      if (e == null) throw AppException('حدد الآلية');
      await sv.equipment.replaceDoc(
        'trip',
        editId,
        () => sv.equipment.addTrip(
          equipmentId: e!,
          date: date.text,
          kind: kind,
          quarry: quarry.text.trim().isEmpty ? null : quarry.text.trim(),
          productId: p,
          trips: (qtyOf(count) ~/ Fx.qScale) < 1
              ? 1
              : qtyOf(count) ~/ Fx.qScale,
          qtyActual: qtyOf(qty),
          tripCost: moneyOf(cost),
          currency: cur,
          driver: driver.text.trim().isEmpty ? null : driver.text.trim(),
          purchaseInvoiceId: kind == 'inbound' ? pInv : null,
          saleInvoiceId: kind == 'outbound' ? sInv : null,
          notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
        ),
      );
      _bump(context);
    },
  );
}

Future<bool> showRentalDialog(BuildContext context, {int? editId}) async {
  final sv = _sv(context);
  final eq = await _opts(
    sv,
    "SELECT id v, name l, rental_rate x FROM equipment WHERE active=1 ORDER BY id",
  );
  final contacts = await _opts(
    sv,
    'SELECT id v, name l FROM contacts WHERE active=1 ORDER BY name',
  );
  final boxes = await _opts(
    sv,
    'SELECT id v, name l, currency_code x FROM cashboxes WHERE active=1',
  );
  final curs = await _opts(
    sv,
    'SELECT code v, code l FROM currencies WHERE active=1',
  );
  final base = await sv.accounting.baseCurrency();
  final date = TextEditingController(text: today()),
      site = TextEditingController(),
      hours = TextEditingController(),
      rate = TextEditingController(),
      fx = TextEditingController(text: '1'),
      paid = TextEditingController(),
      notes = TextEditingController();
  final key = 'r-${DateTime.now().microsecondsSinceEpoch}';
  int? e =
          eq.where((o) => o.label.contains('التركس')).firstOrNull?.id as int? ??
          (eq.firstOrNull?.id as int?),
      c,
      box;
  String cur = base;
  final r0 = e == null
      ? null
      : (await sv.db.q1(
          'SELECT rental_rate,rental_currency FROM equipment WHERE id=?',
          [e],
        ));
  if (r0 != null && (r0['rental_rate'] as int) > 0) {
    rate.text = Fx.fmt(
      r0['rental_rate'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    cur = (r0['rental_currency'] as String?) ?? base;
  }
  Future<void> setCur(String v) async {
    cur = v;
    final r = await sv.currency.latestRate(v);
    fx.text = v == base
        ? '1'
        : (r == null
              ? ''
              : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', ''));
    box = boxes.where((b) => b.extra == v).firstOrNull?.id as int?;
  }

  await setCur(cur);
  if (editId != null) {
    final o = (await sv.db.q1('SELECT * FROM equipment_rentals WHERE id=?', [
      editId,
    ]))!;
    e = o['equipment_id'] as int?;
    date.text = o['date'] as String;
    c = o['contact_id'] as int?;
    site.text = (o['site'] as String?) ?? '';
    hours.text = Fx.fmt(
      o['hours'] as int,
      Fx.qScale,
      trim: true,
    ).replaceAll(',', '');
    rate.text = Fx.fmt(
      o['hour_rate'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    cur = o['currency_code'] as String;
    fx.text = Fx.fmt(
      o['rate'] as int,
      Fx.rScale,
      trim: true,
    ).replaceAll(',', '');
    paid.text = Fx.fmt(
      o['paid'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    box = o['cashbox_id'] as int?;
    notes.text = (o['notes'] as String?) ?? '';
  }
  if (!context.mounted) return false;
  return formDialog(
    context,
    'فاتورة تأجير آلية',
    (set) {
      final total = Fx.lineTotal(qtyOf(hours), moneyOf(rate));
      return [
        Row(
          children: [
            Expanded(
              child: DD(
                label: 'الآلية',
                options: eq,
                value: e,
                onChanged: (v) => set(() => e = v as int?),
              ),
            ),
            gap(),
            Expanded(child: DateF(date, 'تاريخ العمل')),
          ],
        ),
        Picker(
          label: 'الزبون',
          options: contacts,
          value: c,
          onChanged: (o) => c = o?.id as int?,
        ),
        TF(site, 'موقع العمل'),
        Row(
          children: [
            Expanded(
              child: TF(
                hours,
                'عدد الساعات',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
            gap(),
            Expanded(
              child: TF(
                rate,
                'سعر الساعة',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
            gap(),
            SizedBox(
              width: 100,
              child: DD(
                label: 'العملة',
                options: curs,
                value: cur,
                onChanged: (v) async {
                  await setCur(v as String);
                  set(() {});
                },
              ),
            ),
          ],
        ),
        if (cur != base) TF(fx, 'سعر الصرف ($base/$cur)', num: true),
        Row(
          children: [
            Expanded(
              child: TF(
                paid,
                'المبلغ المدفوع',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
            gap(),
            Expanded(
              child: DD(
                label: 'الصندوق',
                options: boxes.where((b) => b.extra == cur).toList(),
                value: box,
                onChanged: (v) => set(() => box = v as int?),
              ),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            'الإجمالي: ${fmtMoney(total, cur)} $cur — الآجل: ${fmtMoney(total - moneyOf(paid), cur)}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        TF(notes, 'ملاحظات'),
      ];
    },
    () async {
      if (e == null) throw AppException('حدد الآلية');
      await sv.equipment.replaceDoc(
        'rental',
        editId,
        () => sv.equipment.addRental(
          equipmentId: e!,
          date: date.text,
          contactId: c,
          site: site.text.trim(),
          hours: qtyOf(hours),
          hourRate: moneyOf(rate),
          currency: cur,
          rate: cur == base ? Fx.rScale : rateOf(fx),
          paid: moneyOf(paid),
          cashboxId: box,
          notes: notes.text.trim(),
          requestKey: key,
        ),
      );
      _bump(context);
    },
  );
}

Future<bool> showHoursDialog(BuildContext context) async {
  final sv = _sv(context);
  final eq = await _opts(
    sv,
    'SELECT id v, name l FROM equipment WHERE active=1 ORDER BY id',
  );
  final date = TextEditingController(text: today()),
      hours = TextEditingController(),
      notes = TextEditingController();
  int? e = eq.firstOrNull?.id as int?;
  if (!context.mounted) return false;
  return formDialog(
    context,
    'تسجيل ساعات تشغيل',
    (set) => [
      DD(
        label: 'الآلية',
        options: eq,
        value: e,
        onChanged: (v) => set(() => e = v as int?),
      ),
      DateF(date, 'التاريخ'),
      TF(hours, 'عدد الساعات', num: true),
      TF(notes, 'ملاحظات'),
    ],
    () async {
      if (e == null) throw AppException('حدد الآلية');
      await sv.equipment.logHours(
        e!,
        date.text,
        qtyOf(hours),
        notes: notes.text.trim(),
      );
    },
  );
}

Future<bool> showEquipExpenseDialog(BuildContext context, {int? editId}) async {
  final sv = _sv(context);
  final eq = await _opts(
    sv,
    'SELECT id v, name l FROM equipment WHERE active=1 ORDER BY id',
  );
  final contacts = await _opts(
    sv,
    'SELECT id v, name l FROM contacts WHERE active=1 ORDER BY name',
  );
  final boxes = await _opts(
    sv,
    'SELECT id v, name l, currency_code x FROM cashboxes WHERE active=1',
  );
  final curs = await _opts(
    sv,
    'SELECT code v, code l FROM currencies WHERE active=1',
  );
  final base = await sv.accounting.baseCurrency();
  final date = TextEditingController(text: today()),
      liters = TextEditingController(),
      amount = TextEditingController(),
      fx = TextEditingController(text: '1'),
      notes = TextEditingController();
  int? e = eq.firstOrNull?.id as int?, box, c;
  String kind = 'fuel', cur = base, pay = 'cash';
  Future<void> setCur(String v) async {
    cur = v;
    final r = await sv.currency.latestRate(v);
    fx.text = v == base
        ? '1'
        : (r == null
              ? ''
              : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', ''));
    box = boxes.where((b) => b.extra == v).firstOrNull?.id as int?;
  }

  await setCur(cur);
  if (editId != null) {
    final o = (await sv.db.q1('SELECT * FROM equipment_expenses WHERE id=?', [
      editId,
    ]))!;
    e = o['equipment_id'] as int?;
    date.text = o['date'] as String;
    kind = o['kind'] as String;
    liters.text = Fx.fmt(
      o['liters'] as int,
      Fx.qScale,
      trim: true,
    ).replaceAll(',', '');
    amount.text = Fx.fmt(
      o['amount'] as int,
      Fx.mScale,
      trim: true,
    ).replaceAll(',', '');
    cur = o['currency_code'] as String;
    fx.text = Fx.fmt(
      o['rate'] as int,
      Fx.rScale,
      trim: true,
    ).replaceAll(',', '');
    pay = o['payment'] as String;
    box = o['cashbox_id'] as int?;
    c = o['contact_id'] as int?;
    notes.text = (o['notes'] as String?) ?? '';
  }
  if (!context.mounted) return false;
  return formDialog(
    context,
    editId == null ? 'مصروف آلية' : 'تعديل مصروف آلية',
    (set) => [
      Row(
        children: [
          Expanded(
            child: DD(
              label: 'الآلية',
              options: eq,
              value: e,
              onChanged: (v) => set(() => e = v as int?),
            ),
          ),
          gap(),
          Expanded(child: DateF(date, 'التاريخ')),
        ],
      ),
      Row(
        children: [
          Expanded(
            child: DD(
              label: 'النوع',
              options: const [
                Opt('fuel', 'مازوت'),
                Opt('oil', 'زيوت'),
                Opt('maintenance', 'صيانة'),
                Opt('parts', 'قطع غيار'),
                Opt('other', 'أخرى'),
              ],
              value: kind,
              onChanged: (v) => set(() => kind = v as String),
            ),
          ),
          gap(),
          if (kind == 'fuel')
            Expanded(child: TF(liters, 'الليترات', num: true)),
        ],
      ),
      Row(
        children: [
          Expanded(child: TF(amount, 'المبلغ', num: true)),
          gap(),
          SizedBox(
            width: 100,
            child: DD(
              label: 'العملة',
              options: curs,
              value: cur,
              onChanged: (v) async {
                await setCur(v as String);
                set(() {});
              },
            ),
          ),
        ],
      ),
      if (cur != base) TF(fx, 'سعر الصرف ($base/$cur)', num: true),
      DD(
        label: 'طريقة الدفع',
        options: const [Opt('cash', 'نقدي'), Opt('credit', 'آجل (على مورد)')],
        value: pay,
        onChanged: (v) => set(() => pay = v as String),
      ),
      if (pay == 'cash')
        DD(
          label: 'الصندوق',
          options: boxes.where((b) => b.extra == cur).toList(),
          value: box,
          onChanged: (v) => set(() => box = v as int?),
        )
      else
        Picker(
          label: 'المورد',
          options: contacts,
          value: c,
          onChanged: (o) => c = o?.id as int?,
        ),
      TF(notes, 'ملاحظات'),
    ],
    () async {
      if (e == null) throw AppException('حدد الآلية');
      await sv.equipment.replaceDoc(
        'equip_exp',
        editId,
        () => sv.equipment.addExpense(
          equipmentId: e!,
          date: date.text,
          kind: kind,
          liters: qtyOf(liters),
          amount: moneyOf(amount),
          currency: cur,
          rate: cur == base ? Fx.rScale : rateOf(fx),
          payment: pay,
          cashboxId: pay == 'cash' ? box : null,
          contactId: pay == 'credit' ? c : null,
          notes: notes.text.trim(),
        ),
      );
      _bump(context);
    },
  );
}
