// Saved templates, their earlier versions and their pictures.
import 'dart:convert';
import 'dart:typed_data';

import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import '../permissions/permissions.dart';

import 'export_service.dart';
import 'template.dart';
import 'template_builtins.dart';

typedef SavedTemplate = ({
  int id,
  String name,
  String kind,
  String json,
  bool isDefault,
});

class TemplateStore {
  TemplateStore(this.db, this.accounting);
  final AppDatabase db;
  final AccountingService accounting;

  static const _versionsKept = 20;
  static const maxImage = 2 * 1024 * 1024;

  static String _now() => DateTime.now().toIso8601String();

  SavedTemplate _of(Map<String, Object?> r) => (
    id: r['id'] as int,
    name: r['name'] as String,
    kind: r['kind'] as String,
    json: r['json'] as String,
    isDefault: r['is_default'] == 1,
  );

  Future<List<SavedTemplate>> list() async => [
    for (final r in await db.q(
      'SELECT * FROM print_templates ORDER BY kind,name',
    ))
      _of(r),
  ];

  Future<SavedTemplate?> get(int id) async {
    final r = await db.q1('SELECT * FROM print_templates WHERE id=?', [id]);
    return r == null ? null : _of(r);
  }

  void _allowed() => accounting.session().need('settings:edit');

  /// Creates, or replaces [id]; what was there is kept as a version.
  Future<int> save({
    int? id,
    required String name,
    required String kind,
    required Template template,
  }) async {
    _allowed();
    final n = name.trim();
    if (n.isEmpty) throw AppException('أدخل اسم القالب');
    final json = template.encode();
    return db.transaction(() async {
      final clash = await db.q1(
        'SELECT id FROM print_templates WHERE kind=? AND name=?',
        [kind, n],
      );
      if (clash != null && clash['id'] != id) {
        throw AppException('يوجد قالب آخر بهذا الاسم لنفس النوع');
      }
      final now = _now();
      if (id == null) {
        id = await db.ins(
          'INSERT INTO print_templates(name,kind,json,created_at,updated_at) VALUES(?,?,?,?,?)',
          [n, kind, json, now, now],
        );
      } else {
        final old = (await get(id!))!;
        if (old.json != json) {
          await db.ins(
            'INSERT INTO print_template_versions(template_id,json,saved_at) VALUES(?,?,?)',
            [id, old.json, now],
          );
          await db.upd(
            'DELETE FROM print_template_versions WHERE template_id=? AND id NOT IN (SELECT id FROM print_template_versions WHERE template_id=? ORDER BY id DESC LIMIT $_versionsKept)',
            [id, id],
          );
        }
        await db.upd(
          'UPDATE print_templates SET name=?,kind=?,json=?,updated_at=? WHERE id=?',
          [n, kind, json, now, id],
        );
      }
      await accounting.audit('update', 'print_template', id!);
      return id!;
    });
  }

  Future<List<Map<String, Object?>>> versions(int id) => db.q(
    'SELECT id,json,saved_at FROM print_template_versions WHERE template_id=? ORDER BY id DESC',
    [id],
  );

  Future<void> delete(int id) async {
    _allowed();
    await db.upd('DELETE FROM print_template_versions WHERE template_id=?', [
      id,
    ]);
    await db.upd('DELETE FROM print_templates WHERE id=?', [id]);
    await accounting.audit('delete', 'print_template', id);
  }

  /// One default per kind; [on] false leaves the kind on the built-in layout.
  Future<void> setDefault(int id, {bool on = true}) async {
    _allowed();
    final t = (await get(id))!;
    if (on && signedKinds.contains(t.kind)) {
      final why = officialProblem(Template.decode(t.json));
      if (why != null) {
        throw AppException(
          'لا يُعتمد هذا القالب رسمياً: $why. يمكنك اختياره عند الطباعة وتخرج النسخة موسومة «غير رسمية».',
        );
      }
    }
    await db.transaction(() async {
      await db.upd('UPDATE print_templates SET is_default=0 WHERE kind=?', [
        t.kind,
      ]);
      if (on) {
        await db.upd('UPDATE print_templates SET is_default=1 WHERE id=?', [
          id,
        ]);
      }
    });
  }

  Future<int> addImage(String name, Uint8List data) async {
    _allowed();
    final png =
        data.length > 4 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E;
    final jpg = data.length > 3 && data[0] == 0xFF && data[1] == 0xD8;
    if (!png && !jpg) throw AppException('الصور المقبولة: PNG أو JPEG');
    if (data.length > maxImage) {
      throw AppException('الصورة أكبر من 2 ميغابايت: صغّرها أولاً');
    }
    return db.ins(
      'INSERT INTO print_assets(name,mime,data,created_at) VALUES(?,?,?,?)',
      [name, png ? 'image/png' : 'image/jpeg', data, _now()],
    );
  }

  Future<List<Map<String, Object?>>> images() =>
      db.q('SELECT id,name,data FROM print_assets ORDER BY id DESC');

  Future<Map<int, Uint8List>> assetsOf(Template t) async {
    final out = <int, Uint8List>{};
    for (final id in {for (final e in t.elements) ?e.asset}) {
      final r = await db.q1('SELECT data FROM print_assets WHERE id=?', [id]);
      if (r != null) out[id] = r['data'] as Uint8List;
    }
    return out;
  }

  /// A template with its pictures, to carry to another computer.
  Future<String> exportFile(SavedTemplate s) async {
    final assets = await assetsOf(Template.decode(s.json));
    return jsonEncode({
      'mizanTemplate': 1,
      'name': s.name,
      'kind': s.kind,
      'template': s.json,
      'images': {
        for (final e in assets.entries) '${e.key}': base64Encode(e.value),
      },
    });
  }

  Future<int> importFile(String content) async {
    _allowed();
    final Map<String, Object?> j;
    final Template t;
    try {
      j = jsonDecode(content) as Map<String, Object?>;
      if (j['mizanTemplate'] != 1) throw const FormatException();
      t = Template.decode(j['template'] as String);
    } catch (_) {
      throw AppException('الملف ليس قالب ميزان صالحاً');
    }
    return db.transaction(() async {
      // pictures get new numbers here
      final renumbered = <int, int>{};
      for (final e in (j['images'] as Map? ?? const {}).entries) {
        renumbered[int.parse('${e.key}')] = await addImage(
          'مستوردة',
          base64Decode('${e.value}'),
        );
      }
      for (final e in t.elements) {
        if (e.asset != null) e.asset = renumbered[e.asset];
      }
      final kind = '${j['kind'] ?? anyKind}';
      var name = '${j['name'] ?? 'قالب مستورد'}';
      for (
        var i = 2;
        await db.q1('SELECT 1 FROM print_templates WHERE kind=? AND name=?', [
              kind,
              name,
            ]) !=
            null;
        i++
      ) {
        name = '${j['name']} ($i)';
      }
      return save(name: name, kind: kind, template: t);
    });
  }

  /// The hook [ExportService.templateFor]: the chosen template, else the
  /// default of the document's kind, else the default for every document.
  Future<PrintTemplate?> resolve(TableDoc d, int? chosen) async {
    if (chosen == 0) return null;
    var s = chosen == null ? null : await get(chosen);
    if (s == null) {
      final r = await db.q1(
        'SELECT * FROM print_templates WHERE is_default=1 AND kind IN (?,?) ORDER BY kind=? LIMIT 1',
        [printKind(d), anyKind, anyKind],
      );
      s = r == null ? null : _of(r);
    }
    if (s == null) return null;
    return (json: s.json, assets: await assetsOf(Template.decode(s.json)));
  }
}
