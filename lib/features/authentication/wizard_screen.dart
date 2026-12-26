import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/currency/currency_service.dart';
import '../../core/fixed.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';

/// First-run wizard. Products/equipment/opening stock can be completed later
/// from their own screens (steps are optional where noted).
class WizardScreen extends ConsumerStatefulWidget {
  const WizardScreen({super.key});
  @override
  ConsumerState<WizardScreen> createState() => _S();
}

class _S extends ConsumerState<WizardScreen> {
  int step = 0;
  final name = TextEditingController(),
      phone = TextEditingController(),
      addr = TextEditingController();
  String base = 'USD';
  final quote = TextEditingController();
  final user = TextEditingController(text: 'admin'),
      full = TextEditingController(text: 'المدير'),
      pw = TextEditingController(),
      pw2 = TextEditingController();
  final cashUsd = TextEditingController(), cashSyp = TextEditingController();
  final backupDir = TextEditingController();
  final keep = TextEditingController(text: '14');
  bool busy = false;

  static const titles = [
    'بيانات المركز',
    'العملة والصرف',
    'كلمة مرور المدير',
    'أرصدة الصندوق الافتتاحية',
    'النسخ الاحتياطي',
  ];

  String get other => base == 'USD' ? 'SYP' : 'USD';

  bool _validate() {
    try {
      if (step == 0 && name.text.trim().isEmpty)
        throw AppException('أدخل اسم المركز');
      if (step == 1 && (Fx.tryParse(quote.text, Fx.mScale) ?? 0) <= 0)
        throw AppException('أدخل سعر الصرف الحالي');
      if (step == 2) {
        if (user.text.trim().isEmpty) throw AppException('أدخل اسم المستخدم');
        if (pw.text != pw2.text)
          throw AppException('كلمتا المرور غير متطابقتين');
        ref.read(servicesProvider).auth;
        _check(pw.text);
      }
      return true;
    } on AppException catch (e) {
      toast(context, e.message, error: true);
      return false;
    }
  }

  void _check(String p) {
    if (p.length < 8) throw AppException('كلمة المرور يجب ألا تقل عن 8 أحرف');
  }

  Future<void> _finish() async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    Session? created;
    final ok = await guard(context, () async {
      final acc = sv.accounting;
      final today0 = today();
      try {
        // Everything (center data, first manager, rates, opening balances and
        // the completion flag) is ONE atomic transaction: a failure leaves no
        // duplicate manager, no partial opening balance and first_run_done=0.
        await sv.db.transaction(() async {
          if (await sv.auth.hasUsers()) {
            throw AppException(
              'يوجد مستخدمون مسبقاً؛ سجّل الدخول بدل إعادة التأسيس',
            );
          }
          await acc.setSetting('center_name', name.text.trim());
          await acc.setSetting('center_phone', phone.text.trim());
          await acc.setSetting('center_address', addr.text.trim());
          await acc.setSetting('base_currency', base);
          await sv.db.upd(
            'UPDATE currencies SET is_base=CASE WHEN code=? THEN 1 ELSE 0 END',
            [base],
          );
          final q = Fx.parse(quote.text, Fx.mScale);
          final rate = CurrencyService.rateFromQuote(other, base, q);
          await sv.currency.setRate(other, rate, today0);
          final roleId =
              (await sv.db.q1(
                    "SELECT id FROM roles WHERE name='المدير'",
                  ))!['id']
                  as int;
          final uid = await sv.auth.createUser(
            user.text,
            full.text,
            pw.text,
            roleId,
            bootstrap: true,
          );
          // limited bootstrap context: only valid inside this transaction
          created = await sv.auth.loadSession(uid);
          sv.session = created;
          await acc.setSetting('backup_dir', backupDir.text.trim());
          await acc.setSetting(
            'backup_keep',
            '${int.tryParse(keep.text.replaceAll(',', '')) ?? 14}',
          );
          final r1 = Fx.rScale;
          final usdRate = base == 'USD'
              ? r1
              : CurrencyService.rateFromQuote(
                  'USD',
                  base,
                  Fx.parse(quote.text, Fx.mScale),
                );
          final sypRate = base == 'SYP'
              ? r1
              : CurrencyService.rateFromQuote(
                  'SYP',
                  base,
                  Fx.parse(quote.text, Fx.mScale),
                );
          for (final e in [
            ('USD', cashUsd, usdRate),
            ('SYP', cashSyp, sypRate),
          ]) {
            final amt = moneyOf(e.$2);
            if (amt > 0) {
              final box =
                  (await sv.db.q1(
                        'SELECT id FROM cashboxes WHERE currency_code=? ORDER BY id LIMIT 1',
                        [e.$1],
                      ))!['id']
                      as int;
              await sv.treasury.openCashbox(box, amt, e.$3, today0);
            }
          }
          await acc.setSetting('first_run_done', '1');
        });
      } catch (_) {
        sv.session =
            null; // rolled back: nothing was created, retry is possible
        rethrow;
      }
      ref.read(sessionProvider.notifier).set(created);
      ref.read(centerNameProvider.notifier).set(name.text.trim());
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) ref.read(firstRunProvider.notifier).set(false);
  }

  Widget _body() {
    switch (step) {
      case 0:
        return Column(
          children: [
            TF(name, 'اسم المركز', autofocus: true),
            gap(),
            TF(phone, 'الهاتف'),
            gap(),
            TF(addr, 'العنوان'),
          ],
        );
      case 1:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DD(
              label: 'العملة المحاسبية الأساسية',
              options: const [
                Opt('USD', 'الدولار الأمريكي USD'),
                Opt('SYP', 'الليرة السورية SYP'),
              ],
              value: base,
              onChanged: (v) => setState(() => base = v as String),
            ),
            gap(),
            const Text(
              'تُدخل أسعار الصرف يدوياً ويمكن تحديثها لاحقاً من الإعدادات.',
              style: TextStyle(color: C.muted),
            ),
            gap(),
            TF(
              quote,
              CurrencyService.quoteLabel(other, base).replaceAll('؟', ''),
            ),
            const Text(
              'مثال: 1 USD = 15000 SYP فاكتب 15000',
              style: TextStyle(color: C.muted, fontSize: 12),
            ),
          ],
        );
      case 2:
        return Column(
          children: [
            TF(user, 'اسم المستخدم'),
            gap(),
            TF(full, 'الاسم الكامل'),
            gap(),
            TF(pw, 'كلمة المرور (8 أحرف على الأقل)', obscure: true),
            gap(),
            TF(pw2, 'تأكيد كلمة المرور', obscure: true),
          ],
        );
      case 3:
        return Column(
          children: [
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'اختياري: اتركهما فارغين إن لم يوجد رصيد.',
                style: TextStyle(color: C.muted),
              ),
            ),
            gap(),
            TF(cashUsd, 'رصيد صندوق الدولار (USD)', num: true),
            gap(),
            TF(cashSyp, 'رصيد صندوق الليرة (SYP)', num: true),
            gap(),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'المواد والأرصدة الافتتاحية للمخزون والآليات: تُستكمل لاحقاً من شاشات المواد والمخزون والآليات.',
                style: TextStyle(color: C.muted, fontSize: 12),
              ),
            ),
          ],
        );
      default:
        return Column(
          children: [
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'مجلد النسخ الاحتياطي (يمكن اختيار قرص خارجي/USB). اتركه فارغاً لاستخدام المجلد الافتراضي.',
                style: TextStyle(color: C.muted),
              ),
            ),
            gap(),
            TF(
              backupDir,
              'مجلد النسخ الاحتياطي',
              suffix: IconButton(
                icon: const Icon(Icons.folder_open),
                onPressed: () async {
                  final d = await FilePicker.getDirectoryPath();
                  if (d != null) setState(() => backupDir.text = d);
                },
              ),
            ),
            gap(),
            TF(keep, 'عدد النسخ المحفوظة', num: true),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SizedBox(
        width: 560,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'مرحباً بك في ميزان',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: C.primary,
                  ),
                ),
                gap(4),
                Text(
                  'الخطوة ${step + 1} من ${titles.length}: ${titles[step]}',
                  style: const TextStyle(color: C.muted),
                ),
                gap(6),
                LinearProgressIndicator(
                  value: (step + 1) / titles.length,
                  color: C.accent,
                ),
                gap(18),
                _body(),
                gap(20),
                Row(
                  children: [
                    if (step > 0)
                      OutlinedButton(
                        onPressed: () => setState(() => step--),
                        child: const Text('السابق'),
                      ),
                    const Spacer(),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () {
                              if (!_validate()) return;
                              if (step == titles.length - 1) {
                                _finish();
                              } else {
                                setState(() => step++);
                              }
                            },
                      child: Text(
                        step == titles.length - 1
                            ? 'إنهاء وبدء العمل'
                            : 'التالي',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
