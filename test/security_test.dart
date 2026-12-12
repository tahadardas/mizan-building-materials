import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/permissions/document_access.dart';
import 'package:mizan/core/permissions/permissions.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/features/reports/doc_opener.dart';
import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<Session> userWith(String role, String name) async {
    final admin = sv.session;
    final uid = await sv.auth.createUser(
      name,
      name,
      'Str0ng-pass!9',
      await id("SELECT id FROM roles WHERE name=?", [role]),
      by: admin,
    );
    return sv.auth.loadSession(uid);
  }

  test(
    'bootstrap is refused once users exist; creation needs a session',
    () async {
      final mgr = await id("SELECT id FROM roles WHERE name='المدير'");
      await expectLater(
        () =>
            sv.auth.createUser('x', 'x', 'Str0ng-pass!9', mgr, bootstrap: true),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        () => sv.auth.createUser('x', 'x', 'Str0ng-pass!9', mgr),
        throwsA(isA<PermissionDenied>()),
      );
    },
  );

  test('login lock after repeated failures; success resets', () async {
    await userWith('البائع', 'lockme');
    for (var i = 0; i < 3; i++) {
      await expectLater(
        () => sv.auth.login('lockme', 'wrong-pass-1'),
        throwsA(isA<AppException>()),
      );
    }
    await expectLater(
      () => sv.auth.login('lockme', 'Str0ng-pass!9'),
      throwsA(isA<AppException>()),
    ); // locked even with the right password
    await db.upd("UPDATE users SET locked_until=NULL WHERE username='lockme'");
    expect((await sv.auth.login('lockme', 'Str0ng-pass!9')).username, 'lockme');
    expect(
      await id("SELECT failed_attempts FROM users WHERE username='lockme'"),
      0,
    );
  });

  test('last active manager cannot be disabled or demoted', () async {
    final adminId = sv.session!.userId;
    final other = await userWith('المحاسب', 'acct');
    final mgrRole = await id("SELECT id FROM roles WHERE name='المدير'");
    // promote acct to manager, then the original admin can be disabled only because another manager exists
    await sv.auth.changeRole(other.userId, mgrRole, sv.session!);
    final second = await sv.auth.loadSession(other.userId);
    await sv.auth.setUserActive(adminId, false, second);
    await expectLater(
      () => sv.auth.setUserActive(other.userId, false, await_(second)),
      throwsA(isA<AppException>()),
    );
  });

  test('a deactivated user can no longer post (session revalidated)', () async {
    final acct = await userWith('المحاسب', 'acct2');
    final admin = sv.session!;
    sv.session = acct;
    final et = await id('SELECT id FROM expense_types LIMIT 1');
    await sv.auth.setUserActive(acct.userId, false, admin);
    await expectLater(
      () => sv.treasury.create(
        VoucherInput(
          type: 'expense',
          date: '2026-03-01',
          cashboxId: usdBox,
          amount: d('1'),
          expenseTypeId: et,
        ),
      ),
      throwsA(isA<AppException>()),
    );
  });

  test(
    'supervisor cannot post payroll or record money; can record attendance',
    () async {
      final sup = await userWith('المشرف', 'sup');
      expect(sup.can('attendance.manage'), true);
      expect(sup.can('payroll.post'), false);
      expect(sup.can('equipment.rentals'), false);
      expect(sup.can('treasury.expense'), false);
      final emp = await db.ins(
        "INSERT INTO employees(code,name,pay_system,wage,currency_code) VALUES('S1','ع','daily',?,'USD')",
        [d('10')],
      );
      sv.session = sup;
      await sv.payroll.setAttendance(emp, '2026-03-02', 'full');
      await expectLater(
        () => sv.payroll.post(emp, '2026-03-02', '2026-03-02', rate: r1),
        throwsA(isA<PermissionDenied>()),
      );
    },
  );

  test(
    'seller cannot execute a payment voucher or change the negative-stock setting',
    () async {
      final seller = await userWith('البائع', 'seller2');
      sv.session = seller;
      await expectLater(
        () => sv.treasury.create(
          VoucherInput(
            type: 'payment',
            date: '2026-03-01',
            cashboxId: usdBox,
            amount: d('1'),
            contactId: supp,
          ),
        ),
        throwsA(isA<PermissionDenied>()),
      );
      expect(seller.can('stock.negative'), false);
      expect(() => seller.permissions.add('x'), throwsUnsupportedError);
    },
  );

  test(
    'D04/D05 B13: a seller cannot open or navigate to purchase invoices',
    () async {
      final pur1 = await sv.trading.saveAndPost(
        purchase(sand, m3, '10', '5', paid: '50'),
      );
      final pur2 = await sv.trading.saveAndPost(
        purchase(sand, m3, '5', '6', paid: '30'),
      );
      final sale1 = await sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('9'),
          ),
        ], paid: '9'),
      );
      final seller = await userWith('البائع', 'seller1');
      // direct open
      await expectLater(
        () => DocumentAccessPolicy.ensureView(db, seller, 'invoice', pur1),
        throwsA(isA<PermissionDenied>()),
      );
      await DocumentAccessPolicy.ensureView(db, seller, 'invoice', sale1);
      // navigation never lands on a purchase
      expect(
        await docNeighborDb(db, 'invoice', sale1, -1, session: seller),
        isNull,
      );
      expect(
        await docNeighborDb(db, 'invoice', sale1, 1, session: seller),
        isNull,
      );
      expect(await docLastDb(db, 'invoice', session: seller), sale1);
      final p2 = (await db.q1(
        'SELECT fiscal_year,number FROM invoices WHERE id=?',
        [pur2],
      ))!;
      expect(
        await docByNumberDb(
          db,
          'invoice',
          sale1,
          '${p2['fiscal_year']}-${p2['number']}',
          session: seller,
        ),
        isNull,
      );
      // the manager still sees everything
      expect(await docLastDb(db, 'invoice', session: sv.session), sale1);
      expect(
        await docNeighborDb(db, 'invoice', pur2, -1, session: sv.session),
        isNotNull,
      );
    },
  );

  test(
    'F03-F08 C10: print/export/copy are authorised at execution time',
    () async {
      final seller = await userWith('البائع', 'seller9');
      sv.session = seller;
      final saleDoc = TableDoc(
        title: 's',
        headers: const ['a'],
        rows: const [],
        module: 'sales',
        needs: {'sales:view'},
      );
      final purDoc = TableDoc(
        title: 'p',
        headers: const ['a'],
        rows: const [],
        module: 'purchases',
        needs: {'purchases:view'},
      );
      final repDoc = TableDoc(
        title: 'r',
        headers: const ['a'],
        rows: const [],
        module: 'reports',
        needs: {'cost.view'},
      );
      // the seller may print a sale, but not export it (no sales:export)
      await ExportService.authorizer!(saleDoc, 'print');
      await expectLater(
        ExportService.authorizer!(saleDoc, 'export'),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        ExportService.authorizer!(saleDoc, 'copy'),
        throwsA(isA<PermissionDenied>()),
      );
      // purchases / cost reports: nothing at all
      for (final a in ['print', 'export', 'copy']) {
        await expectLater(
          ExportService.authorizer!(purDoc, a),
          throwsA(isA<PermissionDenied>()),
        );
        await expectLater(
          ExportService.authorizer!(repDoc, a),
          throwsA(isA<PermissionDenied>()),
        );
      }
      await expectLater(
        ExportService.print(purDoc),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        ExportService.savePdf(repDoc, 'x'),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        ExportService.saveXlsx(purDoc, 'x'),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        ExportService.copyText(repDoc),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        DataGrid.copyAuthorizer!('reports', {'profit.view'}),
        throwsA(isA<PermissionDenied>()),
      );
      // revoked right is honoured although the window/session object is old
      sv.session = seller;
      await sv.db.upd(
        "DELETE FROM role_permissions WHERE permission='sales:print' AND role_id=?",
        [seller.roleId],
      );
      await expectLater(
        ExportService.authorizer!(saleDoc, 'print'),
        throwsA(anything),
      );
      // the manager can do everything
      sv.session = await sv.auth.loadSession(1);
      await ExportService.authorizer!(purDoc, 'export');
      await ExportService.authorizer!(repDoc, 'copy');
    },
  );
}

Session await_(Session s) => s;
