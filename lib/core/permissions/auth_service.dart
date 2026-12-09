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
    if (!bootstrap) by?.require('users:add');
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

  Future<Session> login(String username, String password) async {
    final u = await db.q1('SELECT * FROM users WHERE username=?', [
      username.trim(),
    ]);
    if (u == null ||
        u['active'] != 1 ||
        !verify(password, u['password_hash'] as String)) {
      throw AppException('اسم المستخدم أو كلمة المرور غير صحيحة');
    }
    return loadSession(u['id'] as int);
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
