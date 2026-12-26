// What was issued on paper: signed, kept for ever and checked later. The record
// of a document never changes; a changed document gets a new version.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import '../widgets/common.dart' show fmtMoney, typeLabel;
import 'export_service.dart';
import 'signing_keys.dart';

enum VerifyStatus {
  valid(
    'التوقيع صحيح والسجل الأصلي مطابق. يرجى مطابقة بيانات الورقة مع البيانات المعروضة.',
  ),
  superseded('المستند صحيح لكنه عُدّل بعد إصدار هذه النسخة'),
  cancelled('المستند أُلغي أو حُذف بعد إصداره'),
  badSignature('توقيع غير صحيح: لا تعتمد هذه الورقة'),
  mismatch('الرمز لا يطابق السجل المحفوظ: لا تعتمد هذه الورقة'),
  notFound('التوقيع سليم لكن المستند غير موجود في هذه القاعدة'),
  unknownIssuer('صادر عن جهة أو مفتاح غير معروف: لا يمكن التحقق'),
  unsigned(
    'لا توقيع لهذا المستند: مرحّل بانتظار التوثيق أو أُدخل قبل التوثيق',
  ),
  unknown('لا يوجد مستند بهذا الرقم أو الرمز'),
  unreadable('تعذّرت قراءة الرمز');

  const VerifyStatus(this.message);
  final String message;
}

typedef Verification = ({
  VerifyStatus status,
  Map<String, Object?>? record,
  Map<String, Object?>? payload,
});

typedef Match = ({
  String type,
  String number,
  String date,
  String party,
  int? total,
  String cur,
  int? version,
  Verification result,
});

const _prefix = '71';
const _qrLength = 291;
const _domain = 'mizan-doc-1';

/// Arabic and Persian digits as ASCII, every other character dropped.
String digitsOf(String s) {
  final out = StringBuffer();
  for (final c in s.runes) {
    if (c >= 0x30 && c <= 0x39) out.writeCharCode(c);
    if (c >= 0x660 && c <= 0x669) out.writeCharCode(c - 0x660 + 0x30);
    if (c >= 0x6F0 && c <= 0x6F9) out.writeCharCode(c - 0x6F0 + 0x30);
  }
  return out.toString();
}

/// uuid 16, key 8, hash 32, signature 64 bytes, as digits only: a scanner that
/// types like a keyboard reads it the same in any keyboard layout.
String encodeQr(List<int> bytes) =>
    '$_prefix${BigInt.parse(hex(bytes), radix: 16).toString().padLeft(_qrLength - 2, '0')}';

Uint8List? decodeQr(String digits) {
  if (digits.length != _qrLength || !digits.startsWith(_prefix)) return null;
  final h = BigInt.parse(digits.substring(2)).toRadixString(16);
  return h.length > 240 ? null : unhex(h.padLeft(240, '0'));
}

String shortCode(List<int> hash) {
  final n =
      (BigInt.parse(hex(hash.sublist(0, 8)), radix: 16) %
              BigInt.from(1000000000000))
          .toString()
          .padLeft(12, '0');
  return '${n.substring(0, 4)}-${n.substring(4, 8)}-${n.substring(8)}';
}

List<int> _message(List<int> uuid, List<int> hash) => [
  ...utf8.encode(_domain),
  ...uuid,
  ...hash,
];

class IssueService {
  IssueService(this.db, this.accounting) : keys = SigningKeys(db, accounting);
  final AppDatabase db;
  final AccountingService accounting;
  final SigningKeys keys;

  Future<Map<String, Object?>?> _invoice(
    String type,
    int year,
    Object number,
  ) => db.q1(
    'SELECT v.*, c.name party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.doc_type=? AND v.fiscal_year=? AND v.number=?',
    [type, year, number],
  );

  /// What the signature covers of an invoice.
  Future<Map<String, Object?>> invoiceBody(Map<String, Object?> h) async {
    final items = await db.q(
      'SELECT i.*, p.name pname, u.name uname FROM invoice_items i JOIN products p ON p.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE invoice_id=? ORDER BY i.id',
      [h['id']],
    );
    return {
      'date': h['date'],
      'party': h['party'] ?? '',
      'cur': h['currency_code'],
      'rate': h['rate'],
      'items': [
        for (final i in items)
          [i['pname'], i['uname'], i['qty'], i['unit_price'], i['line_total']],
      ],
      'subtotal': h['subtotal'],
      'discount': h['discount'],
      'transport': h['transport_mode'] == 'separate'
          ? h['transport_amount']
          : 0,
      'total': h['total'],
      'paid': h['paid'],
      'remaining': h['remaining'],
    };
  }

  /// The stable ids behind an invoice's names, signed beside its body.
  Future<Map<String, Object?>> _ids(Map<String, Object?> h) async {
    final items = await db.q(
      'SELECT product_id,unit_id FROM invoice_items WHERE invoice_id=? ORDER BY id',
      [h['id']],
    );
    return {
      'party': h['contact_id'],
      'items': [
        for (final i in items) [i['product_id'], i['unit_id']],
      ],
    };
  }

  /// Whether the invoice now says what [payload] signed. A product, unit or
  /// party renamed since is the same one; choosing another one is a change.
  Future<bool> _unchanged(
    Map<String, Object?> payload,
    Map<String, Object?> h,
  ) async {
    final was = payload['body'] as Map;
    final now =
        jsonDecode(jsonEncode(await invoiceBody(h))) as Map<String, Object?>;
    if (jsonEncode(was) == jsonEncode(now)) return true;
    for (final k in const [
      'date',
      'cur',
      'rate',
      'subtotal',
      'discount',
      'transport',
      'total',
      'paid',
      'remaining',
    ]) {
      if (was[k] != now[k]) return false;
    }
    final a = was['items'] as List, b = now['items'] as List;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      for (var j = 2; j < 5; j++) {
        if ((a[i] as List)[j] != (b[i] as List)[j]) return false;
      }
    }
    final ids = payload['ids'];
    if (ids != null) return jsonEncode(ids) == jsonEncode(await _ids(h));
    // signed before ids were kept: a changed name is a rename only when
    // nothing carries the signed name any more
    Future<bool> kept(String table, Object? old, Object? current) async =>
        old == current ||
        old == '' ||
        await db.q1('SELECT 1 FROM $table WHERE name=?', [old]) == null;
    if (!await kept('contacts', was['party'], now['party'])) return false;
    for (var i = 0; i < a.length; i++) {
      if (!await kept('products', (a[i] as List)[0], (b[i] as List)[0]) ||
          !await kept('units', (a[i] as List)[1], (b[i] as List)[1])) {
        return false;
      }
    }
    return true;
  }

  Map<String, String> _fields(Map<String, Object?> r) {
    final hash = unhex(r['hash'] as String);
    final uuid = unhex(r['uuid'] as String);
    return {
      'document.qr': encodeQr([
        ...uuid,
        ...unhex(r['key_id'] as String),
        ...hash,
        ...(r['signature'] as Uint8List),
      ]),
      'document.code': 'رمز التحقق: ${r['short_code']}  (نسخة ${r['version']})',
      'issue.number': '${r['number']}',
      'issue.date': (r['issued_at'] as String).substring(0, 10),
    };
  }

  Future<Map<String, Object?>?> _latest(String type, String ref) => db.q1(
    'SELECT * FROM document_issues WHERE doc_type=? AND ref=? ORDER BY version DESC LIMIT 1',
    [type, ref],
  );

  /// Gives a posted sale its issue identity right away, from the figures of
  /// that moment. False leaves it waiting; the books are never touched.
  Future<bool> sealPosted(int id) async {
    try {
      final h = await db.q1(
        "SELECT doc_type,fiscal_year,number FROM invoices WHERE id=? AND status='posted' AND number>0 AND doc_type IN ('sale','sale_return')",
        [id],
      );
      // a draft or a purchase has nothing to wait for
      if (h == null) return true;
      final type = h['doc_type'] as String,
          year = h['fiscal_year'] as int,
          number = h['number'] as int;
      final fields = await seal((
        type: type,
        ref: '$type:$year:$number',
        number: '$year-$number',
        year: year,
        body: null,
      ));
      return (fields['document.qr'] ?? '').isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// The values [seal]'s document prints with: its QR and code, issued now if
  /// this content was never signed, or why it carries none.
  Future<Map<String, String>> seal(DocSeal s) async {
    var body = s.body;
    Map<String, Object?>? h;
    if (body == null) {
      h = await _invoice(
        s.type,
        s.year,
        int.parse(s.number.split('-').last),
      );
      if (h == null) return const {};
      if (h['status'] != 'posted') {
        return {
          'document.code': h['status'] == 'cancelled' ? 'ملغاة' : 'مسودة',
        };
      }
      body = await invoiceBody(h);
    }
    final wanted = jsonEncode(body);
    final ids = h == null ? null : await _ids(h);
    Future<bool> same(Map<String, Object?>? r) async {
      if (r == null) return false;
      final signed = (jsonDecode(r['payload'] as String) as Map)
          .cast<String, Object?>();
      return h == null
          ? jsonEncode(signed['body']) == wanted
          : _unchanged(signed, h);
    }

    var latest = await _latest(s.type, s.ref);
    if (await same(latest)) return _fields(latest!);
    final session = accounting.session();
    if (session == null || session.readOnly) {
      return const {'document.code': 'نسخة غير موثّقة'};
    }
    final signer = await keys.signer();
    final issuer = await keys.issuerId();
    return db.transaction(() async {
      latest = await _latest(s.type, s.ref);
      if (await same(latest)) return _fields(latest!);
      final version = ((latest?['version'] as int?) ?? 0) + 1;
      var number = s.number;
      if (number.isEmpty) {
        number =
            latest?['number'] as String? ??
            '${s.year}-${1 + await db.scalarInt('SELECT COUNT(DISTINCT ref) FROM document_issues WHERE doc_type=? AND fiscal_year=?', [s.type, s.year])}';
      }
      final uuid = randomBytes(16);
      final now = DateTime.now().toIso8601String();
      final payload = jsonEncode({
        'v': 1,
        'uuid': hex(uuid),
        'type': s.type,
        'number': number,
        'year': s.year,
        'version': version,
        'issuer': issuer,
        'issuerName': await accounting.setting('center_name'),
        'issuedAt': now,
        'keyId': signer.keyId,
        'body': body,
        'ids': ?ids,
      });
      final hash = hashes.sha256.convert(utf8.encode(payload)).bytes;
      final signature = await SigningKeys.algorithm.sign(
        _message(uuid, hash),
        keyPair: signer.pair,
      );
      final id = await db.ins(
        'INSERT INTO document_issues(uuid,doc_type,ref,number,fiscal_year,version,key_id,payload,hash,signature,short_code,issued_at,issued_by) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)',
        [
          hex(uuid),
          s.type,
          s.ref,
          number,
          s.year,
          version,
          signer.keyId,
          payload,
          hex(hash),
          Uint8List.fromList(signature.bytes),
          shortCode(hash),
          now,
          session.userId,
        ],
      );
      if (latest != null) {
        await db.upd('UPDATE document_issues SET superseded_by=? WHERE id=?', [
          id,
          latest!['id'],
        ]);
      }
      await accounting.audit('issue', s.type, id);
      return _fields((await _latest(s.type, s.ref))!);
    });
  }

  /// A paper left the program: counted and logged, nothing is posted again.
  Future<void> printed(DocSeal s) async {
    final r = await _latest(s.type, s.ref);
    final session = accounting.session();
    if (r == null || session == null || session.readOnly) return;
    await db.upd(
      'UPDATE document_issues SET print_count=print_count+1 WHERE id=?',
      [r['id']],
    );
    await accounting.audit('print', s.type, r['id']);
  }

  Future<bool> _signed(
    List<int> publicKey,
    List<int> uuid,
    List<int> hash,
    List<int> signature,
  ) => SigningKeys.algorithm.verify(
    _message(uuid, hash),
    signature: Signature(
      signature,
      publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
    ),
  );

  Future<Map<String, Object?>?> _key(String id) =>
      db.q1('SELECT public_key FROM signing_keys WHERE key_id=?', [id]);

  static Verification _just(VerifyStatus s) =>
      (status: s, record: null, payload: null);

  /// A scanned or pasted QR, the short code, or a document number.
  Future<Verification> verify(String input) async {
    final text = input.trim();
    final digits = digitsOf(text);
    if (digits.length > 40) return _verifyQr(digits);
    var r = digits.length == 12
        ? await db.q1('SELECT * FROM document_issues WHERE short_code=?', [
            '${digits.substring(0, 4)}-${digits.substring(4, 8)}-${digits.substring(8)}',
          ])
        : null;
    final m = RegExp(r'(\d{4})\s*-\s*(\d+)').firstMatch(
      text.replaceAllMapped(RegExp('[٠-٩۰-۹]'), (x) => digitsOf(x[0]!)),
    );
    r ??= await db.q1(
      "SELECT * FROM document_issues WHERE number=? ORDER BY doc_type='sale' DESC, version DESC LIMIT 1",
      [m == null ? text : '${m[1]}-${m[2]}'],
    );
    if (r != null) return _judge(r);
    if (m != null &&
        await db.q1('SELECT 1 FROM invoices WHERE fiscal_year=? AND number=?', [
              int.parse(m[1]!),
              int.parse(m[2]!),
            ]) !=
            null) {
      return _just(VerifyStatus.unsigned);
    }
    return _just(VerifyStatus.unknown);
  }

  /// Everything a typed number names: each kind of document has its own
  /// sequence, so the same number may be a sale and a statement.
  Future<List<Match>> matches(String input) async {
    final m = RegExp(r'(\d{4})\s*-\s*(\d+)').firstMatch(
      input.replaceAllMapped(RegExp('[٠-٩۰-۹]'), (x) => digitsOf(x[0]!)),
    );
    if (m == null || digitsOf(input).length > 11) return const [];
    final number = '${m[1]}-${m[2]}';
    final out = <Match>[];
    final issued = await db.q(
      'SELECT * FROM document_issues WHERE number=? AND id IN (SELECT MAX(id) FROM document_issues GROUP BY doc_type,ref) ORDER BY doc_type,id',
      [number],
    );
    for (final r in issued) {
      final v = await _judge(r);
      final payload =
          v.payload ??
          (jsonDecode(r['payload'] as String) as Map).cast<String, Object?>();
      final body = (payload['body'] as Map?) ?? const {};
      out.add((
        type: r['doc_type'] as String,
        number: number,
        date: '${body['date'] ?? body['to'] ?? ''}',
        party: '${body['party'] ?? ''}',
        total: body['total'] as int?,
        cur: '${body['cur'] ?? ''}',
        version: r['version'] as int,
        result: v,
      ));
    }
    final unsigned = await db.q(
      "SELECT v.*, c.name party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.fiscal_year=? AND v.number=? AND v.status<>'draft'",
      [int.parse(m[1]!), int.parse(m[2]!)],
    );
    for (final h in unsigned) {
      if (issued.any((r) => r['doc_type'] == h['doc_type'])) continue;
      out.add((
        type: h['doc_type'] as String,
        number: number,
        date: h['date'] as String,
        party: (h['party'] as String?) ?? '',
        total: h['total'] as int,
        cur: h['currency_code'] as String,
        version: null,
        result: _just(VerifyStatus.unsigned),
      ));
    }
    return out;
  }

  Future<Verification> _verifyQr(String digits) async {
    final b = decodeQr(digits);
    if (b == null) return _just(VerifyStatus.unreadable);
    final uuid = b.sublist(0, 16), hash = b.sublist(24, 56);
    // the key comes from our own list, never from the code itself
    final key = await _key(hex(b.sublist(16, 24)));
    if (key == null) return _just(VerifyStatus.unknownIssuer);
    if (!await _signed(
      key['public_key'] as Uint8List,
      uuid,
      hash,
      b.sublist(56),
    )) {
      return _just(VerifyStatus.badSignature);
    }
    final r = await db.q1('SELECT * FROM document_issues WHERE uuid=?', [
      hex(uuid),
    ]);
    if (r == null) return _just(VerifyStatus.notFound);
    if (r['hash'] != hex(hash)) {
      return (status: VerifyStatus.mismatch, record: r, payload: null);
    }
    return _judge(r);
  }

  /// The state of a stored record against its signature and today's books.
  Future<Verification> _judge(Map<String, Object?> r) async {
    final text = r['payload'] as String;
    final hash = hashes.sha256.convert(utf8.encode(text)).bytes;
    final key = await _key(r['key_id'] as String);
    if (key == null) return _just(VerifyStatus.unknownIssuer);
    if (hex(hash) != r['hash'] ||
        !await _signed(
          key['public_key'] as Uint8List,
          unhex(r['uuid'] as String),
          hash,
          r['signature'] as Uint8List,
        )) {
      return (status: VerifyStatus.badSignature, record: r, payload: null);
    }
    final payload = (jsonDecode(text) as Map).cast<String, Object?>();
    var status = r['superseded_by'] == null
        ? VerifyStatus.valid
        : VerifyStatus.superseded;
    final type = r['doc_type'] as String;
    if (type.startsWith('sale')) {
      final n = (r['number'] as String).split('-').last;
      final now = await _invoice(type, r['fiscal_year'] as int, int.parse(n));
      if (now == null || now['status'] == 'cancelled') {
        status = VerifyStatus.cancelled;
      } else if (!await _unchanged(payload, now)) {
        status = VerifyStatus.superseded;
      }
    }
    return (status: status, record: r, payload: payload);
  }

  /// The paper as it was issued, from the signed record alone.
  TableDoc original(Map<String, Object?> record, Map<String, Object?> payload) {
    final body = payload['body'] as Map;
    final type = payload['type'] as String;
    final invoice = type != 'statement';
    final cur = body['cur'] as String;
    String m(Object? v) => fmtMoney(v as int, cur);
    return TableDoc(
      module: invoice ? 'sales' : 'contacts',
      needs: {invoice ? 'sales:view' : 'contacts:view'},
      title:
          '${invoice ? typeLabel(type) : 'كشف حساب'} رقم ${payload['number']} - النسخة الأصلية ${payload['version']}',
      subtitle: payload['issuerName'] as String? ?? '',
      info: [
        'تاريخ الإصدار: ${(payload['issuedAt'] as String).substring(0, 16).replaceFirst('T', ' ')}',
        if (invoice)
          'التاريخ: ${body['date']}    العملة: $cur    الطرف: ${body['party']}'
        else
          'الحساب: ${body['party']}    العملة: $cur    من ${body['from']} إلى ${body['to']}',
      ],
      headers: invoice
          ? const ['المادة', 'الوحدة', 'الكمية', 'السعر', 'الإجمالي']
          : (body['headers'] as List).cast<String>(),
      numeric: invoice ? const {2, 3, 4} : const {3, 4, 5},
      rows: invoice
          ? [
              for (final i in body['items'] as List)
                [
                  (i as List)[0] as String,
                  i[1] as String,
                  Fx.qty(i[2] as int),
                  m(i[3]),
                  m(i[4]),
                ],
            ]
          : [for (final r in body['rows'] as List) (r as List).cast<String>()],
      footer: invoice
          ? [
              'المجموع: ${m(body['subtotal'])}    الخصم: ${m(body['discount'])}    النقل: ${m(body['transport'])}',
              'الإجمالي: ${m(body['total'])} $cur    المدفوع عند الإصدار: ${m(body['paid'])}    المتبقي: ${m(body['remaining'])}',
            ]
          : ['الرصيد الختامي: ${body['closing']}'],
      fields: _fields(record),
    );
  }
}
