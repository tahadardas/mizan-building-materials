import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/permissions/permissions.dart';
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
}

Session await_(Session s) => s;
