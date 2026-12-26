// The acceptance day: figures worked out by hand, then asked of the program.
//   material 25 x 70,000 = 1,750,000   diesel 52 x 15,500 = 806,000
//   driver 150,000   direct cost 2,706,000   per m3 108,240
//   sold 25 x 200,000 = 5,000,000   gross profit 2,294,000     (all SYP)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/backup/backup_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/printing/issue_service.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/features/sales/invoice_doc.dart';

import 'core_test.dart' hide main;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a gravel day from the quarry to the closed box', () async {
    final dir = await Directory.systemTemp.createTemp('mizan_day');
    final file = File('${dir.path}/mizan.db');
    // the shared setup, kept in a file so it can be backed up and restored
    await setup();
    await db.customStatement(
      "VACUUM INTO '${file.path.replaceAll("'", "''")}'",
    );
    await db.close();
    db = await AppDatabase.open(file);
    final session = sv.session;
    sv = Services(db, dir);
    sv.session = session;

    final rate = Fx.parse('0.0001', Fx.rScale);
    // SYP figures as whole units of money
    int syp(num v) => d('$v');
    await sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: '2026-02-01',
        cashboxId: sypBox,
        amount: syp(10000000),
        rate: rate,
      ),
    );
    final driver = await db.ins(
      "INSERT INTO employees(code,name,currency_code) VALUES('D1','سائق التريلا','SYP')",
    );
    final truck = await db.ins(
      "INSERT INTO equipment(code,name) VALUES('T1','تريلا المركز')",
    );

    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-02',
        currency: 'SYP',
        rate: rate,
        contactId: supp,
        freightMode: 'own',
        freightEquipmentId: truck,
        freightAmount: syp(956000),
        driverId: driver,
        driverTrips: 1,
        driverRate: syp(150000),
        items: [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('25'),
            unitPrice: d('70000'),
          ),
        ],
      ),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'expense',
        date: '2026-02-02',
        cashboxId: sypBox,
        amount: syp(806000),
        rate: rate,
        equipmentId: truck,
        expenseTypeId: await id(
          'SELECT id FROM expense_types ORDER BY id LIMIT 1',
        ),
      ),
    );
    // stock worth 2,706,000 SYP = 270.60 USD, 10.824 USD a cubic metre
    final bought = await sv.inventory.balance(gravel);
    expect(bought.qty, d('25'));
    expect(bought.value, d('270.6'));

    Future<int> sell(String qty, String paid) => sv.trading.saveAndPost(
      sale(
        [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d(qty),
            unitPrice: d('200000'),
          ),
        ],
        contact: cust,
        paid: paid,
        cur: 'SYP',
        rate: rate,
        box: sypBox,
      ),
    );
    final cashSale = await sell('10', '2000000');
    final partial = await sell('15', '1000000');
    expect((await sv.inventory.balance(gravel)).qty, 0);
    Future<int> account(String code) async => await db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
      [code],
    );
    // sales 500.00 USD against their cost 270.60: gross profit 229.40
    expect(-await account('4100'), d('500'));
    expect(await account('5100'), d('270.6'));

    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-03',
        cashboxId: sypBox,
        amount: syp(500000),
        rate: rate,
        contactId: cust,
        debtCurrency: 'SYP',
        debtAmount: syp(500000),
      ),
    );
    final line = await id(
      'SELECT id FROM invoice_items WHERE invoice_id=?',
      [partial],
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-04',
        currency: 'SYP',
        rate: rate,
        contactId: cust,
        originalInvoiceId: partial,
        items: [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('200000'),
            originalItemId: line,
          ),
        ],
      ),
    );
    // owed: 3,000,000 - 1,000,000 paid - 500,000 received - 200,000 returned
    expect(
      await sv.accounting.partyBalance('1200', cust, 'SYP'),
      syp(1300000),
    );
    // box: 10,000,000 - 806,000 + 2,000,000 + 1,000,000 + 500,000
    expect(await cash(sypBox), syp(12694000));

    // the invoice and a statement are signed and then recognised
    final doc = await invoiceDoc(sv, cashSale);
    final qr = (await sv.issues.seal(doc.seal!))['document.qr']!;
    expect((await sv.issues.verify(qr)).status, VerifyStatus.valid);
    final statement = (await sv.issues.seal((
      type: 'statement',
      ref: 'day',
      number: '',
      year: 2026,
      body: {
        'party': 'زبون',
        'cur': 'SYP',
        'from': '2026-01-01',
        'to': '2026-02-04',
        'headers': <String>[],
        'rows': <List<String>>[],
        'closing': '1,300,000.00',
      },
    )))['document.qr']!;
    expect((await sv.issues.verify(statement)).status, VerifyStatus.valid);
    expect((await ExportService.pdf(doc)).length, greaterThan(1000));

    await sv.treasury.closeCashbox('2026-02-05', sypBox, syp(12694000));
    await expectBalanced();

    final copy = await sv.backup.backupNow(toDir: dir.path);
    await db.upd("UPDATE contacts SET name='عبث' WHERE id=?", [cust]);
    await BackupService.restoreFile(file, copy, db.close);
    db = await AppDatabase.open(file);
    final restored = Services(db, dir)..session = session;
    expect(
      (await db.q1('SELECT name FROM contacts WHERE id=?', [cust]))!['name'],
      'زبون',
    );
    expect(
      await restored.accounting.cashboxBalance(sypBox),
      syp(12694000),
    );
    expect((await restored.issues.verify(qr)).status, VerifyStatus.valid);
    await db.close();
    await dir.delete(recursive: true);
    db = AppDatabase.memory();
  });
}
