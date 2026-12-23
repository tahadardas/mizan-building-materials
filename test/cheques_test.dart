import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

Future<int> owing() async {
  await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
  return sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      contactId: cust,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ],
    ),
  );
}

Future<int> received() => sv.cheques.add(
  incoming: true,
  contactId: cust,
  currency: 'USD',
  amount: d('100'),
  date: '2026-02-03',
  due: '2026-03-01',
  number: '55',
);

Future<int> debt() => sv.settlement.owed('1200', cust, 'USD');

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('received, then collected: cash grows only then', () async {
    await owing();
    final before = await cash(usdBox);
    final q = await received();
    expect(await debt(), d('50'));
    expect(await cash(usdBox), before);
    await sv.cheques.clear(q, usdBox, '2026-03-01');
    expect(await cash(usdBox), before + d('100'));
    await expectLater(sv.cheques.bounce(q, '2026-03-02'), throwsA(anything));
    await expectBalanced();
  });

  test('a bounced cheque gives the debt back', () async {
    await owing();
    final q = await received();
    await sv.cheques.bounce(q, '2026-03-02');
    expect(await debt(), d('150'));
    expect((await sv.cheques.list()).single['state'], 'bounced');
    await expectBalanced();
  });

  test('our own cheque touches the books when it is paid', () async {
    await owing();
    final q = await sv.cheques.add(
      incoming: false,
      contactId: supp,
      currency: 'USD',
      amount: d('200'),
      date: '2026-02-03',
      due: '2026-03-01',
    );
    expect(await sv.settlement.owed('2100', supp, 'USD'), d('500'));
    await sv.cheques.clear(q, usdBox, '2026-03-01');
    expect(await sv.settlement.owed('2100', supp, 'USD'), d('300'));
    await expectBalanced();
  });
}
