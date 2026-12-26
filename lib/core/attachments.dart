// Pictures and PDFs kept with a document, inside the database so a backup
// carries them. A document is named by its number, which an edit keeps.
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'accounting/accounting_service.dart';
import 'database/app_database.dart';

const attachmentTypes = ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'pdf'];
const _maxBytes = 5 * 1024 * 1024;

class Attachments {
  Attachments(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  Future<List<DRow>> list(String kind, String ref) => db.q(
    'SELECT id,name,size,created_at FROM attachments WHERE kind=? AND ref=? ORDER BY id',
    [kind, ref],
  );

  Future<int> add(String kind, String ref, String name, Uint8List data) async {
    final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
    if (!attachmentTypes.contains(ext)) {
      throw AppException('المرفقات صور أو PDF فقط');
    }
    if (data.length > _maxBytes) {
      throw AppException('حجم الملف أكبر من 5 ميغابايت؛ صغّر الصورة');
    }
    final id = await db.ins(
      'INSERT INTO attachments(kind,ref,name,data,size,created_by,created_at) VALUES(?,?,?,?,?,?,?)',
      [
        kind,
        ref,
        p.basename(name),
        data,
        data.length,
        acc.userId,
        DateTime.now().toIso8601String(),
      ],
    );
    await acc.audit('create', 'attachment', id);
    return id;
  }

  /// Writes a copy to a temporary folder, for the system's viewer to open.
  Future<String> export(int id) async {
    final r = (await db.q1('SELECT name,data FROM attachments WHERE id=?', [
      id,
    ]))!;
    final dir = Directory(p.join(Directory.systemTemp.path, 'mizan_attach'))
      ..createSync(recursive: true);
    final file = File(p.join(dir.path, '$id-${p.basename('${r['name']}')}'));
    await file.writeAsBytes(r['data'] as Uint8List);
    return file.path;
  }

  Future<void> remove(int id) async {
    await db.upd('DELETE FROM attachments WHERE id=?', [id]);
    await acc.audit('delete', 'attachment', id);
  }
}
