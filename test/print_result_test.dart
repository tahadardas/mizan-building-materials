// A print is reported as what happened, never as success when it was not.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/printing/print_settings.dart';
import 'package:printing/printing.dart';

const printer = Printer(url: 'p', name: 'طابعة');

TableDoc doc() => TableDoc(
  title: 'كشف',
  subtitle: '',
  info: const [],
  headers: const ['أ'],
  rows: const [
    ['1'],
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    ExportService.authorizer = (_, _) async {};
  });

  test('a refused, broken or cut-short job is not a success', () async {
    var accept = <bool>[false];
    ExportService.directJob = (printer, bytes, name, format) async =>
        accept.removeAt(0);
    var r = await ExportService.printDirect(doc(), PrintSettings(), printer);
    expect(r.status, PrintStatus.failed);

    accept = [true, false];
    r = await ExportService.printDirect(
      doc(),
      PrintSettings(copies: 3),
      printer,
    );
    expect(r.status, PrintStatus.partial);
    expect(r.message, contains('1'));

    ExportService.directJob = (printer, bytes, name, format) async =>
        throw Exception('الطابعة متوقفة');
    r = await ExportService.printDirect(doc(), PrintSettings(), printer);
    expect(r.status, PrintStatus.failed);
    expect(r.message, contains('الطابعة متوقفة'));

    ExportService.systemJob = (bytes, name) async => false;
    expect((await ExportService.print(doc())).status, PrintStatus.cancelled);
    ExportService.systemJob = (bytes, name) async => true;
    expect((await ExportService.print(doc())).ok, isTrue);
  });
}
