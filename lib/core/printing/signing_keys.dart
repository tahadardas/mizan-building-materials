// The center's signing keys: Ed25519 from a library, the private half sealed by
// Windows. Public halves are kept for ever, so old papers still verify.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import '../permissions/permissions.dart';
import 'dpapi.dart' as dpapi;

typedef Signer = ({String keyId, SimpleKeyPair pair});

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

String hex(List<int> b) =>
    [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

Uint8List unhex(String s) => Uint8List.fromList([
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

class SigningKeys {
  SigningKeys(this.db, this.accounting);
  final AppDatabase db;
  final AccountingService accounting;

  static final algorithm = Ed25519();

  static String _now() => DateTime.now().toIso8601String();

  /// Names this center in every document it issues.
  Future<String> issuerId() async {
    var id = await accounting.setting('issuer_id');
    if (id.isEmpty) {
      id = hex(randomBytes(16));
      await db.ins(
        "INSERT OR IGNORE INTO app_settings(skey,svalue) VALUES('issuer_id',?)",
        [id],
      );
      id = await accounting.setting('issuer_id');
    }
    return id;
  }

  /// The key to sign with; a new one when there is none this computer can open
  /// (a database restored elsewhere).
  Future<Signer> signer() async {
    final r = await db.q1(
      'SELECT * FROM signing_keys WHERE retired_at IS NULL AND private_sealed IS NOT NULL ORDER BY created_at DESC LIMIT 1',
    );
    if (r != null) {
      try {
        final seed = dpapi.unseal(r['private_sealed'] as Uint8List);
        return (
          keyId: r['key_id'] as String,
          pair: await algorithm.newKeyPairFromSeed(seed),
        );
      } catch (_) {
        // sealed for another account: retired below, still good to verify with
      }
    }
    return _create();
  }

  /// Whether some key was sealed for another computer or account: signing
  /// went, or will go, on under a new one until the recovery file brings it
  /// back. What it signed is still checked with its public key.
  Future<bool> hasForeignKey() async {
    for (final r in await db.q(
      'SELECT private_sealed FROM signing_keys WHERE private_sealed IS NOT NULL',
    )) {
      try {
        dpapi.unseal(r['private_sealed'] as Uint8List);
      } catch (_) {
        return true;
      }
    }
    return false;
  }

  Future<Signer> _create() async {
    final seed = randomBytes(32);
    final pair = await algorithm.newKeyPairFromSeed(seed);
    final public = Uint8List.fromList((await pair.extractPublicKey()).bytes);
    final id = hex(hashes.sha256.convert(public).bytes.sublist(0, 8));
    final issuer = await issuerId();
    await db.transaction(() async {
      await db.upd(
        'UPDATE signing_keys SET retired_at=? WHERE retired_at IS NULL',
        [_now()],
      );
      await db.ins(
        'INSERT INTO signing_keys(key_id,issuer_id,public_key,private_sealed,created_at) VALUES(?,?,?,?,?)',
        [id, issuer, public, dpapi.seal(seed), _now()],
      );
    });
    return (keyId: id, pair: pair);
  }

  Future<void> rotate() async {
    accounting.session().need('settings:edit');
    final next = await _create();
    await accounting.audit('create', 'signing_key', next.keyId);
  }

  Future<List<Map<String, Object?>>> list() => db.q(
    'SELECT key_id,created_at,retired_at,private_sealed IS NOT NULL AS own FROM signing_keys ORDER BY created_at DESC',
  );

  static const _rounds = 200000;

  Future<SecretKey> _stretch(String password, List<int> salt) => Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _rounds,
    bits: 256,
  ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);

  /// A recovery file holding the keys this computer can open, under a password.
  Future<String> export(String password) async {
    accounting.session().need('settings:edit');
    if (password.length < 8) {
      throw AppException('كلمة مرور ملف الاسترداد 8 أحرف على الأقل');
    }
    final keys = <Map<String, String>>[];
    for (final r in await db.q(
      'SELECT private_sealed FROM signing_keys WHERE private_sealed IS NOT NULL',
    )) {
      try {
        keys.add({
          'seed': base64Encode(dpapi.unseal(r['private_sealed'] as Uint8List)),
        });
      } catch (_) {}
    }
    if (keys.isEmpty) keys.add(await _firstSeed());
    final salt = randomBytes(16);
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(jsonEncode({'issuer': await issuerId(), 'keys': keys})),
      secretKey: await _stretch(password, salt),
    );
    await accounting.audit('export', 'signing_key', null);
    return jsonEncode({
      'mizanKeys': 1,
      'salt': base64Encode(salt),
      'box': base64Encode(box.concatenation()),
    });
  }

  Future<Map<String, String>> _firstSeed() async {
    await signer();
    final r = await db.q1(
      'SELECT private_sealed FROM signing_keys WHERE retired_at IS NULL',
    );
    return {
      'seed': base64Encode(dpapi.unseal(r!['private_sealed'] as Uint8List)),
    };
  }

  /// Brings back the keys of a recovery file, sealed for this account.
  Future<void> restore(String content, String password) async {
    accounting.session().need('settings:edit');
    final Map<String, Object?> inside;
    try {
      final j = jsonDecode(content) as Map<String, Object?>;
      if (j['mizanKeys'] != 1) throw const FormatException();
      final clear = await AesGcm.with256bits().decrypt(
        SecretBox.fromConcatenation(
          base64Decode(j['box'] as String),
          nonceLength: 12,
          macLength: 16,
        ),
        secretKey: await _stretch(password, base64Decode(j['salt'] as String)),
      );
      inside = jsonDecode(utf8.decode(clear)) as Map<String, Object?>;
    } catch (_) {
      throw AppException('كلمة المرور خاطئة أو الملف ليس ملف استرداد صالحاً');
    }
    final issuer = inside['issuer'] as String;
    await db.transaction(() async {
      await db.upd(
        "INSERT INTO app_settings(skey,svalue) VALUES('issuer_id',?) ON CONFLICT(skey) DO UPDATE SET svalue=excluded.svalue",
        [issuer],
      );
      for (final k in inside['keys'] as List) {
        final seed = base64Decode((k as Map)['seed'] as String);
        final pair = await algorithm.newKeyPairFromSeed(seed);
        final public = Uint8List.fromList(
          (await pair.extractPublicKey()).bytes,
        );
        final id = hex(hashes.sha256.convert(public).bytes.sublist(0, 8));
        await db.upd(
          'INSERT INTO signing_keys(key_id,issuer_id,public_key,private_sealed,created_at) VALUES(?,?,?,?,?) ON CONFLICT(key_id) DO UPDATE SET private_sealed=excluded.private_sealed',
          [id, issuer, public, dpapi.seal(seed), _now()],
        );
      }
    });
    await accounting.audit('import', 'signing_key', null);
  }
}
