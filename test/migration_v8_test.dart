// An upgrade happens whole or not at all, and a newer file is left alone.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late File f;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mzv8');
    f = File('${dir.path}/m.db');
    final d = await AppDatabase.open(f);
    await d.q('SELECT 1');
    await d.close();
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  void raw(String sql) {
    final r = sqlite3.open(f.path);
    r.execute(sql);
    r.close();
  }

  Object? one(String sql) {
    final r = sqlite3.open(f.path);
    final v = r.select(sql).first.values.first;
    r.close();
    return v;
  }

  Future<void> openIt() async {
    final d = await AppDatabase.open(f);
    try {
      await d.q('SELECT 1');
    } finally {
      await d.close();
    }
  }

  test('a file written by a newer version is not touched', () async {
    raw('PRAGMA user_version = 99');
    await expectLater(openIt(), throwsA(anything));
    expect(one('PRAGMA user_version'), 99);
  });

  test('a V7 file becomes V8 and gets the new indexes', () async {
    raw('PRAGMA user_version = 7');
    await openIt();
    expect(one('PRAGMA user_version'), AppDatabase.currentVersion);
    expect(
      one("SELECT COUNT(*) FROM sqlite_master WHERE name='idx_je_source'"),
      1,
    );
    expect(Directory('${dir.path}/backups').listSync(), isNotEmpty);
  });

  test('an upgrade that fails leaves the file as it was', () async {
    // V4 rebuilds the movements table, then fails on the next one
    raw('DROP TABLE negative_stock_layers');
    raw('CREATE VIEW negative_stock_layers AS SELECT 1 x');
    raw('PRAGMA user_version = 3');
    await expectLater(openIt(), throwsA(anything));
    expect(one('PRAGMA user_version'), 3);
    expect(
      one("SELECT COUNT(*) FROM sqlite_master WHERE name LIKE '%_old'"),
      0,
    );
  });
}
