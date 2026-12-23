import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:pointycastle/export.dart';
import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import 'permissions.dart';

/// Password hashing with Argon2id (pointycastle) + user/role management.
class AuthService {
  AuthService(this.db);
  final AppDatabase db;

  static const _m = 8192, _t = 3, _p = 1; // memory KiB, iterations, lanes

  static Uint8List _derive(String pw, Uint8List salt, int m, int t, int p) {
    final g = Argon2BytesGenerator()
      ..init(
        Argon2Parameters(
          Argon2Parameters.ARGON2_id,
          salt,
          desiredKeyLength: 32,
          iterations: t,
          memory: m,
          lanes: p,
          version: Argon2Parameters.ARGON2_VERSION_13,
        ),
      );
    final out = Uint8List(32);
    g.deriveKey(Uint8List.fromList(utf8.encode(pw)), 0, out, 0);
    return out;
  }

  static String hash(String pw) {
    final r = Random.secure();
    final salt = Uint8List.fromList(List.generate(16, (_) => r.nextInt(256)));
    final h = _derive(pw, salt, _m, _t, _p);
    return 'argon2id\$m=$_m,t=$_t,p=$_p\$${base64.encode(salt)}\$${base64.encode(h)}';
  }

  static bool verify(String pw, String stored) {
    final parts = stored.split(r'$');
    if (parts.length != 4 || parts[0] != 'argon2id') return false;
    final kv = {
      for (final e in parts[1].split(','))
        e.split('=')[0]: int.parse(e.split('=')[1]),
    };
    final salt = base64.decode(parts[2]);
    final exp = base64.decode(parts[3]);
    final got = _derive(
      pw,
      Uint8List.fromList(salt),
      kv['m']!,
      kv['t']!,
      kv['p']!,
    );
    var d = 0;
    for (var i = 0; i < exp.length; i++) {
      d |= exp[i] ^ got[i];
    }
    return d == 0 && exp.length == got.length;
  }

  static void validatePassword(String pw) {
    const weak = {
      '12345678',
      'password',
      'admin123',
      'admin1234',
      '123456789',
      'qwertyui',
      '11111111',
    };
    if (pw.length < 8) throw AppException('كلمة المرور يجب ألا تقل عن 8 أحرف');
    if (weak.contains(pw.toLowerCase()))
      throw AppException('كلمة مرور ضعيفة ومعروفة، اختر غيرها');
  }

  Future<bool> hasUsers() async =>
      await db.scalarInt('SELECT COUNT(*) FROM users') > 0;

  Future<int> createUser(
    String username,
    String fullName,
    String password,
    int roleId, {
    bool bootstrap = false,
    Session? by,
  }) async {
    if (bootstrap) {
      // The very first manager only: refuse once any user exists.
      if (await hasUsers())
        throw AppException('التأسيس الأولي غير متاح: يوجد مستخدمون');
    } else {
      if (by == null) throw PermissionDenied('users:add');
      by.require('users:add');
      await _assertGrantable(roleId, by);
    }
    validatePassword(password);
    if (username.trim().isEmpty) throw AppException('اسم المستخدم مطلوب');
    final id = await db.ins(
      'INSERT INTO users(username,full_name,password_hash,role_id,created_at) VALUES(?,?,?,?,?)',
      [
        username.trim(),
        fullName.trim(),
        hash(password),
        roleId,
        DateTime.now().toIso8601String(),
      ],
    );
    await db.ins(
      'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id,new_data) VALUES(?,?,?,?,?,?)',
      [
        DateTime.now().toIso8601String(),
        by?.userId,
        'create',
        'user',
        '$id',
        jsonEncode({'username': username}),
      ],
    );
    return id;
  }

  Future<void> changePassword(
    int userId,
    String newPassword, {
    Session? by,
  }) async {
    if (by == null || (by.userId != userId && !by.can('users:edit')))
      throw AppException('غير مصرح');
    validatePassword(newPassword);
    await db.upd('UPDATE users SET password_hash=? WHERE id=?', [
      hash(newPassword),
      userId,
    ]);
    await db.ins(
      'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id) VALUES(?,?,?,?,?)',
      [
        DateTime.now().toIso8601String(),
        by.userId,
        'password',
        'user',
        '$userId',
      ],
    );
  }

  /// Progressive delay after repeated failures: 3 free attempts, then
  /// 30s, 1m, 2m ... capped at 15 minutes. Reset after a successful login.
  Future<Session> login(String username, String password) async {
    final u = await db.q1('SELECT * FROM users WHERE username=?', [
      username.trim(),
    ]);
    const bad = 'اسم المستخدم أو كلمة المرور غير صحيحة';
    if (u == null) throw AppException(bad);
    final until = u['locked_until'] as String?;
    if (until != null && until.isNotEmpty) {
      final t = DateTime.tryParse(until);
      if (t != null && t.isAfter(DateTime.now())) {
        final s = t.difference(DateTime.now()).inSeconds + 1;
        throw AppException(
          'الحساب مقفل مؤقتاً بسبب محاولات فاشلة. حاول بعد $s ثانية',
        );
      }
    }
    if (u['active'] != 1 || !verify(password, u['password_hash'] as String)) {
      final n = (u['failed_attempts'] as int) + 1;
      String? lock;
      if (n >= 3) {
        final secs = (30 * (1 << (n - 3).clamp(0, 5))).clamp(30, 900);
        lock = DateTime.now().add(Duration(seconds: secs)).toIso8601String();
      }
      await db.upd(
        'UPDATE users SET failed_attempts=?, locked_until=? WHERE id=?',
        [n, lock, u['id']],
      );
      await db.ins(
        'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id) VALUES(?,?,?,?,?)',
        [
          DateTime.now().toIso8601String(),
          u['id'],
          'login_failed',
          'user',
          '${u['id']}',
        ],
      );
      throw AppException(bad);
    }
    final role = await db.q1('SELECT active FROM roles WHERE id=?', [
      u['role_id'],
    ]);
    if (role == null || role['active'] != 1) {
      throw AppException('مجموعة الصلاحيات الخاصة بهذا الحساب موقوفة');
    }
    await db.upd(
      'UPDATE users SET failed_attempts=0, locked_until=NULL WHERE id=?',
      [u['id']],
    );
    // transparently upgrade old hash parameters
    final stored = u['password_hash'] as String;
    if (!stored.contains('m=$_m,t=$_t,p=$_p')) {
      await db.upd('UPDATE users SET password_hash=? WHERE id=?', [
        hash(password),
        u['id'],
      ]);
    }
    return loadSession(u['id'] as int);
  }

  /// Cheap re-validation used before every mutation: the account and role are
  /// still active and the permissions were not changed since login.
  Future<void> validate(Session s) async {
    final u = await db.q1(
      'SELECT u.active ua, r.active ra, u.role_id FROM users u JOIN roles r ON r.id=u.role_id WHERE u.id=?',
      [s.userId],
    );
    if (u == null || u['ua'] != 1 || u['ra'] != 1) {
      throw AppException('تم إيقاف حسابك. سجّل الدخول من جديد.');
    }
    if (u['role_id'] != s.roleId) {
      throw AppException('تغيّرت مجموعة صلاحياتك. سجّل الدخول من جديد.');
    }
    final cnt = await db.scalarInt(
      'SELECT COUNT(*) FROM role_permissions WHERE role_id=?',
      [s.roleId],
    );
    if (cnt != s.permissions.length) {
      throw AppException('تغيّرت صلاحياتك. سجّل الدخول من جديد.');
    }
  }

  Future<int> _activeManagers({int? except}) => db.scalarInt(
    "SELECT COUNT(*) FROM users u JOIN roles r ON r.id=u.role_id WHERE r.name='المدير' AND u.active=1 AND u.id<>?",
    [except ?? -1],
  );

  /// Changes a user's role. Refuses to remove the last active manager and to
  /// grant more than the actor holds.
  Future<void> changeRole(int userId, int roleId, Session by) async {
    by.require('users:edit');
    if (by.userId == userId)
      throw AppException('لا يمكنك تغيير مجموعة حسابك الحالي');
    final u = await db.q1(
      'SELECT u.id,r.name rname FROM users u JOIN roles r ON r.id=u.role_id WHERE u.id=?',
      [userId],
    );
    if (u == null) throw AppException('مستخدم غير موجود');
    if (u['rname'] == 'المدير' && await _activeManagers(except: userId) == 0) {
      throw AppException('لا يمكن إزالة آخر مدير فعال');
    }
    await _assertGrantable(roleId, by);
    await db.upd('UPDATE users SET role_id=? WHERE id=?', [roleId, userId]);
    await db.ins(
      'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id,new_data) VALUES(?,?,?,?,?,?)',
      [
        DateTime.now().toIso8601String(),
        by.userId,
        'role',
        'user',
        '$userId',
        jsonEncode({'role_id': roleId}),
      ],
    );
  }

  Future<void> setUserActive(int userId, bool active, Session by) async {
    by.require('users:edit');
    if (!active) {
      if (by.userId == userId)
        throw AppException('لا يمكنك إيقاف حسابك الحالي');
      final u = await db.q1(
        'SELECT r.name rname FROM users u JOIN roles r ON r.id=u.role_id WHERE u.id=?',
        [userId],
      );
      if (u?['rname'] == 'المدير' &&
          await _activeManagers(except: userId) == 0) {
        throw AppException('لا يمكن إيقاف آخر مدير فعال');
      }
    }
    await db.upd('UPDATE users SET active=? WHERE id=?', [
      active ? 1 : 0,
      userId,
    ]);
    await db.ins(
      'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id) VALUES(?,?,?,?,?)',
      [
        DateTime.now().toIso8601String(),
        by.userId,
        active ? 'activate' : 'deactivate',
        'user',
        '$userId',
      ],
    );
  }

  Future<void> renameUser(int userId, String fullName, Session by) async {
    by.require('users:edit');
    if (fullName.trim().isEmpty) throw AppException('اكتب الاسم');
    await db.upd('UPDATE users SET full_name=? WHERE id=?', [
      fullName.trim(),
      userId,
    ]);
    await _userAudit(by, 'update', userId);
  }

  /// Removes a user who never recorded anything; one who did is only stopped,
  /// so documents keep the name of who wrote them.
  Future<void> deleteUser(int userId, Session by) async {
    by.require('users:edit');
    if (by.userId == userId) throw AppException('لا يمكنك حذف حسابك الحالي');
    await db.transaction(() async {
      final u = await db.q1(
        'SELECT u.active,r.name rname FROM users u JOIN roles r ON r.id=u.role_id WHERE u.id=?',
        [userId],
      );
      if (u == null) throw AppException('المستخدم غير موجود');
      if (u['rname'] == 'المدير' &&
          u['active'] == 1 &&
          await _activeManagers(except: userId) == 0) {
        throw AppException('لا يمكن حذف آخر مدير فعال');
      }
      final wrote = await db.scalarInt(
        "SELECT COUNT(*) FROM audit_logs WHERE user_id=? AND act NOT IN ('login','logout','login_failed')",
        [userId],
      );
      if (wrote > 0) {
        throw AppException(
          'لا يمكن حذفه لأنه سجّل عمليات باسمه. أوقفه من «إيقاف / تفعيل».',
        );
      }
      await db.upd('DELETE FROM users WHERE id=?', [userId]);
      await _userAudit(by, 'delete', userId);
    });
  }

  Future<void> _userAudit(Session by, String act, int userId) => db.ins(
    'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id) VALUES(?,?,?,?,?)',
    [DateTime.now().toIso8601String(), by.userId, act, 'user', '$userId'],
  );

  /// A non-manager may only hand out roles whose permissions he already holds.
  Future<void> _assertGrantable(int roleId, Session by) async {
    final mgr = await db.q1("SELECT id FROM roles WHERE name='المدير'");
    if (by.roleId == mgr?['id']) return;
    final perms = (await db.q(
      'SELECT permission FROM role_permissions WHERE role_id=?',
      [roleId],
    )).map((e) => e['permission'] as String);
    for (final p in perms) {
      if (!by.can(p))
        throw AppException('لا يمكنك منح صلاحية لا تملكها: ${Perm.label(p)}');
    }
  }

  Future<Session> loadSession(int userId) async {
    final u = (await db.q1('SELECT * FROM users WHERE id=?', [userId]))!;
    final perms = await db.q(
      'SELECT permission FROM role_permissions WHERE role_id=?',
      [u['role_id']],
    );
    return Session(
      userId: userId,
      username: u['username'] as String,
      fullName: u['full_name'] as String,
      roleId: u['role_id'] as int,
      permissions: perms.map((e) => e['permission'] as String).toSet(),
    );
  }

  Future<void> setRolePermissions(
    int roleId,
    Set<String> perms,
    Session by,
  ) async {
    by.require('users:edit');
    final r = await db.q1('SELECT name FROM roles WHERE id=?', [roleId]);
    if (r?['name'] == 'المدير')
      throw AppException('لا يمكن تعديل صلاحيات المدير');
    final mgr = await db.q1("SELECT id FROM roles WHERE name='المدير'");
    if (by.roleId != mgr?['id']) {
      if (by.roleId == roleId)
        throw AppException('لا يمكنك تعديل صلاحيات مجموعتك');
      for (final p in perms) {
        if (!by.can(p))
          throw AppException('لا يمكنك منح صلاحية لا تملكها: ${Perm.label(p)}');
      }
    }
    await db.transaction(() async {
      await db.upd('DELETE FROM role_permissions WHERE role_id=?', [roleId]);
      for (final p in perms) {
        await db.ins(
          'INSERT INTO role_permissions(role_id,permission) VALUES(?,?)',
          [roleId, p],
        );
      }
    });
  }
}
