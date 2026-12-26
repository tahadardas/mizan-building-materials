import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/fields.dart';

Future<void> showAttendanceDialog(BuildContext c) => showDialog(
  context: c,
  builder: (_) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 900, maxHeight: 660),
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: AttendanceSheet(),
      ),
    ),
  ),
);

class _Rec {
  String status = 'full';
  final ot = TextEditingController(),
      late = TextEditingController(),
      short = TextEditingController();
  bool locked = false;
}

/// Bulk attendance for all active employees for one date.
class AttendanceSheet extends ConsumerStatefulWidget {
  const AttendanceSheet({super.key});
  @override
  ConsumerState<AttendanceSheet> createState() => _S();
}

class _S extends ConsumerState<AttendanceSheet> {
  final date = TextEditingController(text: today());
  List<DRow> emps = [];
  final recs = <int, _Rec>{};
  bool loading = true, busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = ref.read(servicesProvider).db;
    emps = await db.q(
      'SELECT id,name,job_title FROM employees WHERE active=1 ORDER BY name',
    );
    final att = await db.q('SELECT * FROM attendance WHERE date=?', [
      date.text,
    ]);
    recs.clear();
    for (final e in emps) {
      final r = _Rec();
      final a = att.where((x) => x['employee_id'] == e['id']).firstOrNull;
      if (a != null) {
        r.status = a['status'] as String;
        String f(int v) =>
            v == 0 ? '' : Fx.fmt(v, Fx.qScale, trim: true).replaceAll(',', '');
        r.ot.text = f(a['overtime_hours'] as int);
        r.late.text = f(a['late_hours'] as int);
        r.short.text = f(a['short_hours'] as int);
      }
      r.locked =
          await db.scalarInt(
            "SELECT COUNT(*) FROM payroll_entries WHERE employee_id=? AND status='posted' AND ? BETWEEN start_date AND end_date",
            [e['id'], date.text],
          ) >
          0;
      recs[e['id'] as int] = r;
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    var n = 0, skipped = 0;
    final ok = await guard(context, () async {
      for (final e in emps) {
        final r = recs[e['id']]!;
        if (r.locked) {
          skipped++;
          continue;
        }
        await sv.payroll.setAttendance(
          e['id'] as int,
          date.text,
          r.status,
          overtime: qtyOf(r.ot),
          late: qtyOf(r.late),
          short: qtyOf(r.short),
        );
        n++;
      }
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      toast(
        context,
        'تم حفظ دوام $n عامل${skipped > 0 ? ' (تخطي $skipped: فترة محتسبة)' : ''}',
      );
      ref.read(tickProvider.notifier).bump();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              'تسجيل الدوام',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: C.primary,
              ),
            ),
            gap(16),
            SizedBox(
              width: 170,
              child: DateF(
                date,
                'التاريخ',
                onChanged: () {
                  if (DateTime.tryParse(date.text) != null) _load();
                },
              ),
            ),
            const Spacer(),
            BusyButton(
              busy: busy,
              onPressed: busy ? null : _save,
              icon: Icons.save,
              label: 'حفظ الدوام',
            ),
          ],
        ),
        gap(8),
        Expanded(
          child: emps.isEmpty
              ? const Center(
                  child: Text('لا يوجد عمال فعالون. أضفهم من بطاقات العمال.'),
                )
              : ListView(
                  children: [
                    for (final e in emps)
                      Container(
                        color: emps.indexOf(e).isOdd ? C.stripe : C.surface,
                        padding: const EdgeInsets.symmetric(
                          vertical: 4,
                          horizontal: 6,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text(
                                '${e['name']}${e['job_title'] != null ? ' - ${e['job_title']}' : ''}',
                              ),
                            ),
                            SizedBox(
                              width: 150,
                              child: IgnorePointer(
                                ignoring: recs[e['id']]!.locked,
                                child: DD(
                                  label: 'الحالة',
                                  options: const [
                                    Opt('full', 'يوم كامل'),
                                    Opt('half', 'نصف يوم'),
                                    Opt('absent', 'غائب'),
                                  ],
                                  value: recs[e['id']]!.status,
                                  onChanged: (v) => setState(
                                    () => recs[e['id']]!.status = v as String,
                                  ),
                                ),
                              ),
                            ),
                            gap(6),
                            SizedBox(
                              width: 100,
                              child: TF(
                                recs[e['id']]!.ot,
                                'ساعات إضافية',
                                num: true,
                                readOnly:
                                    recs[e['id']]!.status == 'absent' ||
                                    recs[e['id']]!.locked,
                              ),
                            ),
                            gap(6),
                            SizedBox(
                              width: 100,
                              child: TF(
                                recs[e['id']]!.late,
                                'تأخير (س)',
                                num: true,
                                readOnly:
                                    recs[e['id']]!.status == 'absent' ||
                                    recs[e['id']]!.locked,
                              ),
                            ),
                            gap(6),
                            SizedBox(
                              width: 100,
                              child: TF(
                                recs[e['id']]!.short,
                                'ناقصة (س)',
                                num: true,
                                readOnly:
                                    recs[e['id']]!.status == 'absent' ||
                                    recs[e['id']]!.locked,
                              ),
                            ),
                            if (recs[e['id']]!.locked)
                              const Padding(
                                padding: EdgeInsetsDirectional.only(start: 6),
                                child: Icon(
                                  Icons.lock,
                                  size: 18,
                                  color: C.muted,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        gap(6),
        Row(
          children: [
            const Expanded(
              child: Text(
                'الأيام الغائبة لا تُحتسب لها ساعات إضافية أو تأخير (منعاً لتكرار الخصم).',
                style: TextStyle(color: C.muted, fontSize: 12),
              ),
            ),
            // as a tab of the workers section there is nothing to close
            if (ModalRoute.of(context) is DialogRoute)
              OutlinedButton(style: Act.close.quiet, 
                onPressed: () => Navigator.maybePop(context),
                child: const Text('إغلاق'),
              ),
          ],
        ),
      ],
    );
  }
}
