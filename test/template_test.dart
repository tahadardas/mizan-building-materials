// Templates: every ready one prints, a saved one survives, a file round-trips.
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/printing/print_settings.dart';
import 'package:mizan/core/printing/template.dart';
import 'package:mizan/core/printing/template_builtins.dart';

import 'core_test.dart' hide main;
import 'export_test.dart' show sample;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('text takes values by name and nothing else', () {
    expect(fill('{{a.b}} - {{ x }} {{none}}', {'a.b': '1', 'x': '2'}), '1 - 2 ');
    expect(() => Template.decode('{"v":2}'), throwsFormatException);
    expect(() => Template.decode('drop table'), throwsFormatException);
  });

  test('every ready template prints a long document on several pages', () async {
    for (final b in builtinTemplates) {
      final t = b.build();
      expect(Template.decode(t.encode()).encode(), t.encode(), reason: b.name);
      ExportService.templateFor = (_, _) async =>
          (json: t.encode(), assets: <int, Uint8List>{});
      final bytes = await ExportService.pdf(sample(count: 90));
      final pages = RegExp(
        r'/Type\s*/Page\b',
      ).allMatches(String.fromCharCodes(bytes)).length;
      expect(pages, greaterThan(1), reason: b.name);
    }
    ExportService.templateFor = null;
  });

  test('a saved template is kept, versioned, carried and restored', () async {
    await setup();
    final store = sv.templates;
    final t = builtinTemplates.first.build();
    final id = await store.save(name: 'فاتورتي', kind: anyKind, template: t);
    expect(await store.resolve(sample(), null), isNull);
    await store.setDefault(id);
    expect((await store.resolve(sample(), null))!.json, t.encode());
    expect(await store.resolve(sample(), 0), isNull);

    t.margin = 15;
    await store.save(id: id, name: 'فاتورتي', kind: anyKind, template: t);
    final old = await store.versions(id);
    expect(Template.decode(old.single['json'] as String).margin, 10);

    final copy = await store.importFile(
      await store.exportFile((await store.get(id))!),
    );
    expect((await store.get(copy))!.name, 'فاتورتي (2)');
    expect((await store.get(copy))!.json, t.encode());
    await expectLater(store.importFile('{}'), throwsA(anything));
    await store.delete(copy);
    expect(await store.list(), hasLength(1));
    expect(
      (await ExportService.pdf(sample(), PrintSettings(template: id))).length,
      greaterThan(1000),
    );
  });
}
