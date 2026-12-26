// Waiting in widget tests: until the screen is quiet, never for a fixed time.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/widgets/grid.dart';

/// Lets real work (the database) and fake time (debouncers, animations) run
/// until nothing is loading and no frame is waiting, three rounds in a row.
/// Fails after [limit] rounds instead of hanging.
Future<void> settleUi(WidgetTester t, {int least = 6, int limit = 600}) async {
  var quiet = 0;
  for (var i = 0; i < limit; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
    await t.pump(const Duration(milliseconds: 60));
    final busy =
        t.binding.hasScheduledFrame ||
        find.byType(CircularProgressIndicator).evaluate().isNotEmpty ||
        find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
    quiet = busy ? 0 : quiet + 1;
    if (i >= least && quiet >= 3) return;
  }
  fail('الشاشة لم تهدأ بعد $limit جولة');
}

/// What a Services leaves wired in statics; cleared between test files that
/// share one process.
void resetGlobals() {
  ExportService.letterhead = null;
  ExportService.authorizer = null;
  DataGrid.copyAuthorizer = null;
  GridStore.load = null;
  GridStore.save = null;
  GridStore.session.clear();
  ExportService.loadSettings = null;
  ExportService.saveSettings = null;
  ExportService.templateFor = null;
  ExportService.sealer = null;
  ExportService.printLog = null;
}
