// Straight-line wear of the center's machines, a month at a time:
// 5350 depreciation against 1590 accumulated, so profit carries it.
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class DepreciationService {
  DepreciationService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  Future<void> _account(String code, String name, String type) => db.upd(
    'INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES(?,?,?,1)',
    [code, name, type],
  );

  /// Machines with a schedule, and how much has been written off each.
  Future<List<DRow>> assets() => db.q(
    'SELECT a.*, e.name, COALESCE((SELECT SUM(amount) FROM depreciation_runs r WHERE r.asset_id=a.id),0) done '
    'FROM equipment_assets a JOIN equipment e ON e.id=a.equipment_id WHERE a.active=1 ORDER BY e.name',
  );

  /// [cost] and [salvage] are in the base currency. [addAsset] books the value
  /// of a machine the center already owned; leave it off when its purchase is
  /// already in the books.
  Future<int> setUp({
    required int equipmentId,
    required int cost,
    required int salvage,
    required int months,
    required String start,
    bool addAsset = true,
  }) async {
    acc.session().need('equipment:edit');
    if (cost <= 0 || salvage < 0 || salvage >= cost) {
      throw AppException('القيمة يجب أن تكون أكبر من قيمة الخردة');
    }
    if (months <= 0) throw AppException('العمر الإنتاجي بالأشهر أكبر من صفر');
    if (DateTime.tryParse(start) == null) throw AppException('تاريخ غير صالح');
    return db.transaction(() async {
      if (await db.q1(
            'SELECT 1 FROM equipment_assets WHERE equipment_id=? AND active=1',
            [equipmentId],
          ) !=
          null) {
        throw AppException('لهذه الآلية جدول إهلاك؛ ألغِه أولاً');
      }
      final id = await db.ins(
        'INSERT INTO equipment_assets(equipment_id,cost,salvage,months,start,in_books) VALUES(?,?,?,?,?,?)',
        [equipmentId, cost, salvage, months, start, addAsset ? 1 : 0],
      );
      await _account('1500', 'الآليات', 'asset');
      if (addAsset) {
        final base = await acc.baseCurrency();
        await acc.post(
          date: start,
          sourceType: 'asset_opening',
          sourceId: id,
          description: 'قيمة آلية مملوكة',
          lines: [
            JLine.dr('1500', cost, currency: base, equipmentId: equipmentId),
            JLine.cr('3900', cost, currency: base),
          ],
        );
      }
      await acc.audit('create', 'depreciation', id);
      return id;
    });
  }

  /// Writes every month that has ended by [upTo] and is not yet written. A
  /// month inside a closed period is not touched: its share is recorded at the
  /// end of the first open month, and counted in `late`.
  Future<({int written, int late})> run(String upTo) async {
    acc.session().need('equipment:edit');
    final end = DateTime.parse('${upTo}T00:00:00Z');
    return db.transaction(() async {
      var written = 0, late = 0;
      final through = await acc.setting('closed_through');
      // where the share of a closed month goes; none while [upTo] is closed too
      String? open;
      if (through.isNotEmpty && upTo.compareTo(through) > 0) {
        final next = DateTime.parse(
          '${through}T00:00:00Z',
        ).add(const Duration(days: 1));
        final last = DateTime.utc(next.year, next.month + 1, 0);
        open = (last.isAfter(end) ? end : last).toIso8601String().substring(
          0,
          10,
        );
      }
      final base = await acc.baseCurrency();
      for (final a in await assets()) {
        final start = DateTime.parse(a['start'] as String);
        final total = (a['cost'] as int) - (a['salvage'] as int);
        final months = a['months'] as int;
        for (var k = 0; k < months; k++) {
          final last = DateTime.utc(start.year, start.month + k + 1, 0);
          if (last.isAfter(end)) break;
          final date = last.toIso8601String().substring(0, 10);
          final month = date.substring(0, 7);
          if (await db.q1(
                'SELECT 1 FROM depreciation_runs WHERE asset_id=? AND month=?',
                [a['id'], month],
              ) !=
              null) {
            continue;
          }
          final closed = through.isNotEmpty && date.compareTo(through) <= 0;
          if (closed && open == null) continue;
          final posted = closed ? open! : date;
          final amount =
              Fx.mulDiv(total, k + 1, months) - Fx.mulDiv(total, k, months);
          if (amount == 0) continue;
          await _account('5350', 'إهلاك الآليات', 'expense');
          await _account('1590', 'مجمع إهلاك الآليات', 'asset');
          final id = await db.ins(
            'INSERT INTO depreciation_runs(asset_id,month,date,amount) VALUES(?,?,?,?)',
            [a['id'], month, posted, amount],
          );
          final eq = a['equipment_id'] as int;
          await acc.post(
            date: posted,
            sourceType: 'depreciation',
            sourceId: id,
            description:
                'إهلاك ${a['name']} عن $month${closed ? ' (مستدرك بعد الإقفال)' : ''}',
            lines: [
              JLine.dr('5350', amount, currency: base, equipmentId: eq),
              JLine.cr('1590', amount, currency: base, equipmentId: eq),
            ],
          );
          written++;
          if (closed) late++;
        }
      }
      return (written: written, late: late);
    });
  }

  /// Ends a schedule. What was written in open months is reversed; a closed
  /// month stays as it was reported.
  Future<void> cancel(int assetId, {required String reason}) async {
    acc.session().need('equipment:edit');
    AccountingService.needReason(reason);
    await db.transaction(() async {
      final a = (await db.q1('SELECT * FROM equipment_assets WHERE id=?', [
        assetId,
      ]))!;
      final through = await acc.setting('closed_through');
      bool open(String d) => through.isEmpty || d.compareTo(through) > 0;
      for (final r in await db.q(
        'SELECT * FROM depreciation_runs WHERE asset_id=?',
        [assetId],
      )) {
        if (!open(r['date'] as String)) continue;
        await acc.reverse(
          'depreciation',
          r['id'] as int,
          r['date'] as String,
          'إلغاء جدول إهلاك: $reason',
        );
        await db.upd('DELETE FROM depreciation_runs WHERE id=?', [r['id']]);
      }
      if (a['in_books'] == 1) {
        await acc.reverse(
          'asset_opening',
          assetId,
          // today, when the month it was entered in is closed
          await acc.reversalDate('asset_opening', assetId),
          'إلغاء جدول إهلاك: $reason',
        );
      }
      await db.upd('UPDATE equipment_assets SET active=0 WHERE id=?', [
        assetId,
      ]);
      await acc.audit(
        'cancel',
        'depreciation',
        assetId,
        newData: {'reason': reason},
      );
    });
  }
}
