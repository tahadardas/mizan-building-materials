import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';

/// The maintenance buttons and what the last run reported.
class MaintenanceCard extends ConsumerStatefulWidget {
  const MaintenanceCard({super.key});
  @override
  ConsumerState<MaintenanceCard> createState() => _MC();
}

class _MC extends ConsumerState<MaintenanceCard> {
  List<String> report = [];

  Future<void> _run(String what, Future<List<String>> Function() job) async {
    if (!await confirm(
      context,
      '$what\n\nتؤخذ نسخة احتياطية أولاً. لا تغلق البرنامج حتى تظهر النتيجة.',
      yes: 'ابدأ',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => report = []);
    await guard(context, () async {
      final out = await job();
      if (mounted) setState(() => report = out);
    }, ok: 'انتهت الصيانة');
  }

  @override
  Widget build(BuildContext context) {
    final m = ref.read(servicesProvider).maintenance;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'الصيانة',
              style: TextStyle(fontWeight: FontWeight.w800, color: C.primary),
            ),
            const Text(
              'إعادة الاحتساب تغيّر الكلفة والأرباح فقط. الكميات وأرصدة الزبائن والموردين والعمال والصناديق تبقى كما هي.',
            ),
            gap(),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                BusyButton(
                  kind: BusyKind.outlined,
                  icon: Icons.calculate_outlined,
                  label: 'إعادة احتساب الوسطي والسالب',
                  onPressed: () => _run(
                    'إعادة احتساب الكلفة الوسطية والبيع بالسالب وكلفة المبيعات من أول حركة؟',
                    m.recost,
                  ),
                ),
                BusyButton(
                  kind: BusyKind.outlined,
                  icon: Icons.storage_outlined,
                  label: 'صيانة قاعدة البيانات',
                  onPressed: () => _run(
                    'فحص قاعدة البيانات وإعادة بناء فهارسها وضغطها؟',
                    m.database,
                  ),
                ),
                BusyButton(
                  icon: Icons.build_outlined,
                  label: 'صيانة كاملة',
                  onPressed: () => _run(
                    'صيانة كاملة: إعادة الاحتساب وقاعدة البيانات وكل الفحوصات؟',
                    m.full,
                  ),
                ),
              ],
            ),
            if (report.isNotEmpty) gap(),
            for (final line in report)
              Text(
                bidi(line),
                style: TextStyle(
                  color: line.startsWith('خلل') ? C.danger : C.success,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
