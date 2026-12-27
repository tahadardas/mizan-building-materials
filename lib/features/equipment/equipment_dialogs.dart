import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/excavation.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/windows.dart';
import '../reports/doc_opener.dart';

Services _sv(BuildContext c) =>
    ProviderScope.containerOf(c).read(servicesProvider);
void _bump(BuildContext c) =>
    ProviderScope.containerOf(c).read(tickProvider.notifier).bump();

/// ◀ [number] ▶ bar for the equipment edit dialogs (new = "جديد").
Widget Function(BuildContext) _navBar(
  Services sv,
  String kind,
  int? editId,
  Future<bool> Function(BuildContext, int) open,
) => (dc) {
  Future<void> go(int? n) async {
    if (n == null) {
      toast(dc, 'لا يوجد مستند', error: true);
      return;
    }
    final nav = Navigator.of(dc, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    nav.pop(false);
    await open(ctx, n);
  }

  return FutureBuilder<String>(
    future: () async {
      if (editId == null) return 'جديد';
      final t = switch (kind) {
        'rental' => 'equipment_rentals',
        'equip_exp' => 'equipment_expenses',
        _ => null,
      };
      if (t == null) return '$editId';
      final r = await sv.db.q1('SELECT fiscal_year,number FROM $t WHERE id=?', [
        editId,
      ]);
      return '${r?['fiscal_year']}-${r?['number']}';
    }(),
    builder: (_, s) => DocNavBar(
      label: s.data ?? '',
      onPrev: () async => go(
        editId == null
            ? await docLastDb(sv.db, kind, live: true, session: sv.session)
            : await docNeighborDb(
                sv.db,
                kind,
                editId,
                -1,
                live: true,
                session: sv.session,
              ),
      ),
      onNext: () async {
        if (editId == null) {
          toast(dc, 'هذا مستند جديد لم يُحفظ بعد', error: true);
          return;
        }
        await go(
          await docNeighborDb(
            sv.db,
            kind,
            editId,
            1,
            live: true,
            session: sv.session,
          ),
        );
      },
      onJump: (t) async {
        final base =
            editId ??
            await docLastDb(sv.db, kind, live: true, session: sv.session);
        if (base == null) return;
        await go(
          await docByNumberDb(sv.db, kind, base, t, session: sv.session),
        );
      },
    ),
  );
};

Future<List<Opt>> _opts(Services sv, String sql) async =>
    (await sv.db.q(sql)).map((r) => Opt(r['v']!, '${r['l']}', r['x'])).toList();

Future<bool> showTripDialog(BuildContext context, {int? editId}) async {
  // the window outlives the screen that asked for it
  context = Windows.i.stable(context);
  final sv = _sv(context);
  final key = 't-${DateTime.now().microsecondsSinceEpoch}';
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
    "SELECT id v, 'فاتورة شراء ' || fiscal_year || '-' || number || ' (' || date || ')' l FROM invoices WHERE doc_type='purchase' AND status<>'cancelled' AND number>0 ORDER BY id DESC",
  );
  final sells = await _opts(
    sv,
    "SELECT id v, 'فاتورة بيع ' || fiscal_year || '-' || number || ' (' || date || ')' l FROM invoices WHERE doc_type='sale' AND status<>'cancelled' AND number>0 ORDER BY id DESC",
  );
  final date = TextEditingController(text: today()),
      quarry = TextEditingController(),
      count = TextEditingController(text: '1'),
      qty = TextEditingController(),
      cost = TextEditingController(),
      driver = TextEditingController(),
      estCost = TextEditingController(),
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
  final reason = TextEditingController();
  return formDialog(
    context,
    editId == null ? 'تسجيل نقلة' : 'تعديل نقلة',
    window: true,
    windowKey: editId == null ? null : 'trip:$editId',
    (set) => [
      if (editId != null) ReasonField(reason),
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
          Expanded(child: TF(qty, 'الكمية (وحدة المخزون)', num: true)),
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
              'فاتورة الشراء المرتبطة (اتركها فارغة: تُستلم الكمية الآن بتكلفة مؤقتة)',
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
      if (kind == 'inbound' && pInv == null && p != null)
        TF(
          estCost,
          'تكلفة تقديرية لوحدة المخزون (فقط إن لم توجد تكلفة سابقة للمادة)',
          num: true,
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
          estUnitCost: estCost.text.trim().isEmpty ? null : moneyOf(estCost),
          requestKey: key,
        ),
        reason: reason.text,
      );
      _bump(context);
    },
    navBar: _navBar(sv, 'trip', editId, (c, n) => showTripDialog(c, editId: n)),
  );
}

Future<bool> showRentalDialog(BuildContext context, {int? editId}) async {
  // the window outlives the screen that asked for it
  context = Windows.i.stable(context);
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
      notes = TextEditingController(),
      len = TextEditingController(),
      wid = TextEditingController(),
      hei = TextEditingController(),
      cnt = TextEditingController(text: '1');
  // pricing by the hour, or by the cubic metre for digging pits
  var byVolume = false;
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

  final agreed = TextEditingController();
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
    if ((o['discount'] as int? ?? 0) != 0) {
      agreed.text = Fx.fmt(
        o['total'] as int,
        Fx.mScale,
        trim: true,
      ).replaceAll(',', '');
    }
    notes.text = (o['notes'] as String?) ?? '';
    final dig = parseExcavationNote(notes.text);
    if (dig != null) {
      byVolume = true;
      String t(int v) => Fx.fmt(v, Fx.qScale, trim: true).replaceAll(',', '');
      len.text = t(dig.length);
      wid.text = t(dig.width);
      hei.text = t(dig.height);
      cnt.text = t(dig.count);
      notes.text = dig.rest;
    }
  }
  if (!context.mounted) return false;
  int volume() =>
      excavationVolume(qtyOf(len), qtyOf(wid), qtyOf(hei), qtyOf(cnt));
  final reason = TextEditingController();
  return formDialog(
    context,
    editId == null ? 'فاتورة تأجير آلية' : 'تعديل فاتورة تأجير',
    window: true,
    windowKey: editId == null ? null : 'rental:$editId',
    (set) {
      final qty = byVolume ? volume() : qtyOf(hours);
      final gross = Fx.lineTotal(qty, moneyOf(rate));
      final total = agreed.text.trim().isEmpty ? gross : moneyOf(agreed);
      return [
        if (editId != null) ReasonField(reason),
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
        DD(
          label: 'طريقة الحساب',
          options: const [
            Opt(false, 'بالساعة'),
            Opt(true, 'بالمتر المكعب (حفر جور)'),
          ],
          value: byVolume,
          onChanged: (v) => set(() => byVolume = v as bool),
        ),
        if (byVolume) ...[
          Row(
            children: [
              Expanded(
                child: TF(
                  len,
                  'الطول (م)',
                  num: true,
                  onChanged: (_) => set(() {}),
                ),
              ),
              gap(),
              Expanded(
                child: TF(
                  wid,
                  'العرض (م)',
                  num: true,
                  onChanged: (_) => set(() {}),
                ),
              ),
              gap(),
              Expanded(
                child: TF(
                  hei,
                  'الارتفاع (م)',
                  num: true,
                  onChanged: (_) => set(() {}),
                ),
              ),
              gap(),
              Expanded(
                child: TF(
                  cnt,
                  'عدد الجور',
                  num: true,
                  onChanged: (_) => set(() {}),
                ),
              ),
            ],
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              'الحجم: ${Fx.qty(volume())} م³',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
        Row(
          children: [
            if (!byVolume) ...[
              Expanded(
                child: TF(
                  hours,
                  'عدد الساعات',
                  num: true,
                  onChanged: (_) => set(() {}),
                ),
              ),
              gap(),
            ],
            Expanded(
              child: TF(
                rate,
                byVolume ? 'سعر المتر المكعب' : 'سعر الساعة',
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
        Row(
          children: [
            Expanded(
              child: TF(
                agreed,
                'المبلغ بعد الحسم أو التقريب (اختياري)',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
            gap(),
            // what was received settles the bill; the odd rest is let go
            OutlinedButton(
              onPressed: moneyOf(paid) <= 0
                  ? null
                  : () => set(() => agreed.text = paid.text.trim()),
              child: const Text('اعتبر الباقي حسماً'),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            'الإجمالي: ${fmtMoney(total, cur)} $cur${total == gross ? '' : ' (${total < gross ? 'حسم' : 'تقريب'} ${fmtMoney((gross - total).abs(), cur)})'} — الآجل: ${fmtMoney(total - moneyOf(paid), cur)}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        TF(notes, 'ملاحظات'),
      ];
    },
    () async {
      if (e == null) throw AppException('حدد الآلية');
      if (byVolume && volume() <= 0) {
        throw AppException('أدخل الطول والعرض والارتفاع وعدد الجور');
      }
      await sv.equipment.replaceDoc(
        'rental',
        editId,
        () => sv.equipment.addRental(
          equipmentId: e!,
          date: date.text,
          contactId: c,
          site: site.text.trim(),
          hours: byVolume ? volume() : qtyOf(hours),
          hourRate: moneyOf(rate),
          currency: cur,
          rate: cur == base ? Fx.rScale : rateOf(fx),
          paid: moneyOf(paid),
          agreed: agreed.text.trim().isEmpty ? null : moneyOf(agreed),
          cashboxId: box,
          notes: byVolume
              ? excavationNote(
                  qtyOf(len),
                  qtyOf(wid),
                  qtyOf(hei),
                  qtyOf(cnt),
                  notes.text,
                )
              : notes.text.trim(),
          requestKey: key,
        ),
        reason: reason.text,
      );
      _bump(context);
    },
    navBar: _navBar(
      sv,
      'rental',
      editId,
      (c, n) => showRentalDialog(c, editId: n),
    ),
  );
}

/// [row]: a logged line being corrected.
Future<bool> showHoursDialog(BuildContext context, {DRow? row}) async {
  // the window outlives the screen that asked for it
  context = Windows.i.stable(context);
  final sv = _sv(context);
  final eq = await _opts(
    sv,
    'SELECT id v, name l FROM equipment WHERE active=1 ORDER BY id',
  );
  final date = TextEditingController(
        text: row == null ? today() : '${row['date']}',
      ),
      hours = TextEditingController(
        text: row == null
            ? ''
            : Fx.fmt(
                row['hours'] as int,
                Fx.qScale,
                trim: true,
              ).replaceAll(',', ''),
      ),
      notes = TextEditingController(text: '${row?['notes'] ?? ''}');
  int? e = row?['equipment_id'] as int? ?? eq.firstOrNull?.id as int?;
  if (!context.mounted) return false;
  return formDialog(
    context,
    row == null ? 'تسجيل ساعات تشغيل' : 'تعديل ساعات تشغيل',
    window: true,
    windowKey: row == null ? null : 'hours:${row['id']}',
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
      if (row == null) {
        await sv.equipment.logHours(
          e!,
          date.text,
          qtyOf(hours),
          notes: notes.text.trim(),
        );
      } else {
        await sv.equipment.updateHours(
          row['id'] as int,
          e!,
          date.text,
          qtyOf(hours),
          notes: notes.text.trim(),
        );
      }
    },
  );
}

/// An oil change or repair: the same document as any machine expense.
Future<bool> showMaintenanceDialog(BuildContext context) =>
    showEquipExpenseDialog(context, newKind: 'oil');

Future<bool> showEquipExpenseDialog(
  BuildContext context, {
  int? editId,
  String newKind = 'fuel',
}) async {
  // the window outlives the screen that asked for it
  context = Windows.i.stable(context);
  final sv = _sv(context);
  final key = 'x-${DateTime.now().microsecondsSinceEpoch}';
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
      notes = TextEditingController(),
      labor = TextEditingController(),
      parts = TextEditingController(),
      partsNote = TextEditingController(),
      workshop = TextEditingController(),
      doneBy = TextEditingController(),
      billNo = TextEditingController();
  final workers = (await _opts(
    sv,
    'SELECT id v, name l FROM employees WHERE active=1 ORDER BY name',
  )).map((o) => o.label).toList();
  int? e = eq.firstOrNull?.id as int?, box, c;
  String kind = newKind, cur = base, pay = 'cash';
  bool isJob() => const ['oil', 'maintenance', 'parts'].contains(kind);
  int total() => isJob() ? moneyOf(labor) + moneyOf(parts) : moneyOf(amount);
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
    String money(int v) =>
        v == 0 ? '' : Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');
    var lab = (o['labor'] as int?) ?? 0, prt = (o['parts'] as int?) ?? 0;
    // recorded before the two were kept apart
    if (lab == 0 && prt == 0 && isJob()) {
      kind == 'maintenance'
          ? lab = o['amount'] as int
          : prt = o['amount'] as int;
    }
    labor.text = money(lab);
    parts.text = money(prt);
    partsNote.text = (o['parts_note'] as String?) ?? '';
    workshop.text = (o['workshop'] as String?) ?? '';
    doneBy.text = (o['done_by'] as String?) ?? '';
    billNo.text = (o['bill_no'] as String?) ?? '';
  }
  if (!context.mounted) return false;
  final what = isJob() ? 'صيانة آلية' : 'مصروف آلية';
  final reason = TextEditingController();
  return formDialog(
    context,
    editId == null ? what : 'تعديل $what',
    window: true,
    windowKey: editId == null ? null : 'equip_exp:$editId',
    (set) => [
      if (editId != null) ReasonField(reason),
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
                Opt('oil', 'غيار زيت / زيوت'),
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
      if (isJob()) ...[
        Row(
          children: [
            Expanded(
              child: TF(
                doneBy,
                'اسم من قام بالصيانة',
                suffix: workers.isEmpty
                    ? null
                    : PopupMenuButton<String>(
                        tooltip: 'اختيار من العمال',
                        icon: const Icon(Icons.people_outline),
                        onSelected: (v) => doneBy.text = v,
                        itemBuilder: (_) => [
                          for (final w in workers)
                            PopupMenuItem(value: w, child: Text(w)),
                        ],
                      ),
              ),
            ),
            gap(),
            Expanded(child: TF(workshop, 'مركز الصيانة أو الميكانيكي')),
          ],
        ),
        TF(partsNote, 'القطع والزيوت المستبدلة', lines: 2),
        Row(
          children: [
            Expanded(
              child: TF(
                labor,
                'أجرة اليد',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
            gap(),
            Expanded(
              child: TF(
                parts,
                'ثمن القطع',
                num: true,
                onChanged: (_) => set(() {}),
              ),
            ),
          ],
        ),
        TF(billNo, 'رقم فاتورة مركز الصيانة'),
      ],
      Row(
        children: [
          Expanded(
            child: isJob()
                ? InputDecorator(
                    decoration: const InputDecoration(labelText: 'الإجمالي'),
                    child: Text(
                      Fx.fmt(total(), Fx.mScale, trim: true),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  )
                : TF(amount, 'المبلغ', num: true),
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
          amount: total(),
          currency: cur,
          rate: cur == base ? Fx.rScale : rateOf(fx),
          payment: pay,
          cashboxId: pay == 'cash' ? box : null,
          contactId: pay == 'credit' ? c : null,
          notes: notes.text.trim(),
          labor: isJob() ? moneyOf(labor) : 0,
          parts: isJob() ? moneyOf(parts) : 0,
          partsNote: isJob() ? partsNote.text.trim() : null,
          workshop: isJob() ? workshop.text.trim() : null,
          doneBy: isJob() ? doneBy.text.trim() : null,
          billNo: isJob() ? billNo.text.trim() : null,
          requestKey: key,
        ),
        reason: reason.text,
      );
      _bump(context);
    },
    navBar: _navBar(
      sv,
      'equip_exp',
      editId,
      (c, n) => showEquipExpenseDialog(c, editId: n),
    ),
  );
}
