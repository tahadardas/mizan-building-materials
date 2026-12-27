// An oil change or repair: labour and parts, who did it and where, the
// workshop's invoice number, paid from a cash box or owed to a supplier.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';

import 'core_test.dart';

void main() {
  late int truck;

  setUp(() async {
    await setup();
    truck = await id("SELECT id FROM equipment WHERE name='التريلا'");
  });
  tearDown(() => db.close());

  Future<int> job({
    int? labor,
    int? parts,
    String kind = 'maintenance',
    String payment = 'cash',
    int? contact,
  }) => sv.equipment.addExpense(
    equipmentId: truck,
    date: '2026-02-03',
    kind: kind,
    amount: (labor ?? 0) + (parts ?? 0),
    labor: labor ?? 0,
    parts: parts ?? 0,
    partsNote: 'فلتر زيت وسيور',
    workshop: 'ورشة الأمين',
    doneBy: 'أبو أحمد',
    billNo: 'F-77',
    currency: 'USD',
    rate: r1,
    payment: payment,
    cashboxId: payment == 'cash' ? usdBox : null,
    contactId: contact,
  );

  test(
    'a job keeps its details and takes labour plus parts from the box',
    () async {
      final before = await cash(usdBox);
      final x = await job(labor: d('20'), parts: d('35'), kind: 'oil');
      final r = (await db.q1('SELECT * FROM equipment_expenses WHERE id=?', [
        x,
      ]))!;
      expect(r['labor'], d('20'));
      expect(r['parts'], d('35'));
      expect(r['amount'], d('55'));
      expect(r['parts_note'], 'فلتر زيت وسيور');
      expect(r['workshop'], 'ورشة الأمين');
      expect(r['done_by'], 'أبو أحمد');
      expect(r['bill_no'], 'F-77');
      expect(await cash(usdBox), before - d('55'));
      await expectBalanced();
    },
  );

  test('labour and parts must add up to the amount', () async {
    await expectLater(
      () => sv.equipment.addExpense(
        equipmentId: truck,
        date: '2026-02-03',
        kind: 'maintenance',
        amount: d('50'),
        labor: d('20'),
        parts: d('10'),
        currency: 'USD',
        rate: r1,
        payment: 'cash',
        cashboxId: usdBox,
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('editing a job replaces its details and keeps its number', () async {
    final x = await job(labor: d('20'), parts: d('35'));
    final no = (await db.q1(
      'SELECT number FROM equipment_expenses WHERE id=?',
      [x],
    ))!['number'];
    final before = await cash(usdBox);
    final y = await sv.equipment.replaceDoc(
      'equip_exp',
      x,
      () => job(labor: d('25'), parts: d('35')), reason: 'تصحيح');
    final r = (await db.q1('SELECT * FROM equipment_expenses WHERE id=?', [
      y,
    ]))!;
    expect(r['number'], no);
    expect(r['labor'], d('25'));
    expect(await cash(usdBox), before - d('5'));
    await expectBalanced();
  });

  test('on credit it is owed to the workshop', () async {
    final before = await cash(usdBox);
    await job(labor: d('10'), parts: d('5'), payment: 'credit', contact: supp);
    expect(await cash(usdBox), before);
    await expectBalanced();
  });
}
