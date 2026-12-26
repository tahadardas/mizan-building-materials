import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/policies.dart';
import '../../core/fixed.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';

/// Every rule the center can choose, saved together.
class PoliciesTab extends ConsumerStatefulWidget {
  const PoliciesTab({super.key});
  @override
  ConsumerState<PoliciesTab> createState() => _PoliciesTabState();
}

class _PoliciesTabState extends ConsumerState<PoliciesTab> {
  final values = <String, String>{};
  final discount = TextEditingController(),
      tripCost = TextEditingController(),
      tripCostFrom = TextEditingController();
  bool equalLevies = true, loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    for (final key in Policy.defaults.keys) {
      values[key] = await sv.accounting.policy(key);
    }
    discount.text = values[Policy.maxDiscount]!;
    equalLevies = await sv.partners.equalLevies();
    tripCostFrom.text = await sv.accounting.setting('own_freight_cost_from');
    final cost = int.tryParse(await sv.accounting.setting('own_trip_cost'));
    if (cost != null && cost > 0) {
      tripCost.text = Fx.fmt(cost, Fx.mScale, trim: true).replaceAll(',', '');
    }
    if (mounted) setState(() => loaded = true);
  }

  Future<void> _save() => guard(context, () async {
    final sv = ref.read(servicesProvider);
    sv.session.need('settings:edit');
    final max = int.tryParse(discount.text.trim());
    if (max == null || max < 0 || max > 100) {
      throw AppException('أقصى خصم: رقم من 0 إلى 100');
    }
    values[Policy.maxDiscount] = '$max';
    final from = tripCostFrom.text.trim();
    if (from.isNotEmpty && DateTime.tryParse(from) == null) {
      throw AppException('تاريخ بدء تحميل النقل غير صالح');
    }
    final changed = <String, String>{};
    for (final e in values.entries) {
      if (await sv.accounting.policy(e.key) != e.value) {
        changed[e.key] = e.value;
      }
    }
    final own = {
      'own_freight_cost_from': from,
      'own_trip_cost': tripCost.text.trim().isEmpty
          ? ''
          : '${Fx.parse(tripCost.text.trim(), Fx.mScale)}',
    };
    for (final e in own.entries) {
      if (await sv.accounting.setting(e.key) != e.value) {
        changed[e.key] = e.value;
      }
    }
    // the two that let money or stock go below zero need their own permission
    if (changed.containsKey(Policy.negativeStock) ||
        changed.containsKey(Policy.strictLimits)) {
      sv.session.need('stock.negative');
    }
    for (final e in changed.entries) {
      await sv.accounting.setSetting(e.key, e.value);
    }
    if (changed[Policy.deliverAll] == '1') {
      await sv.accounting.setSetting('delivery_from', today());
    }
    if (equalLevies != await sv.partners.equalLevies()) {
      await sv.partners.setEqualLevies(equalLevies);
    }
    await sv.accounting.audit(
      'update',
      'settings',
      'policies',
      newData: changed,
    );
  }, ok: 'تم حفظ السياسات');

  Widget _switch(String key, String title, String help) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(help, style: const TextStyle(color: C.muted, fontSize: 12)),
    value: values[key] == '1',
    onChanged: (v) => setState(() => values[key] = v ? '1' : '0'),
  );

  Widget _group(String title, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          ...children,
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: SingleChildScrollView(
        child: SizedBox(
          width: 640,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _group('المخزون', [
                _switch(
                  Policy.negativeStock,
                  'السماح بالبيع بالسالب (بيع كمية أكبر من المتوفر)',
                  'يُسعَّر الجزء غير المتوفر بآخر كلفة معروفة، ويظهر الرصيد بالسالب حتى يصل شراء. يحتاج البائع أيضاً صلاحية البيع بالسالب.',
                ),
              ]),
              _group('نقل الآليات الخاصة', [
                TF(
                  tripCostFrom,
                  'من تاريخ: أجرة النقل كلفة على المادة لا إيراد (YYYY-MM-DD)',
                ),
                gap(),
                TF(tripCost, 'كلفة النقلة المعتمدة بالعملة المحاسبية', num: true),
                const Text(
                  'فارغ: كما كان. المستندات قبل هذا التاريخ لا تتغير. تُملأ الأجرة من كلفة النقلة حين تترك فارغة.',
                  style: TextStyle(color: C.muted, fontSize: 12),
                ),
              ]),
              _group('البيع', [
                _switch(
                  Policy.creditSales,
                  'السماح بالبيع الآجل',
                  'مغلق: كل فاتورة مبيعات تُدفع كاملة.',
                ),
                _switch(
                  Policy.creditLimit,
                  'منع البيع فوق سقف دين الزبون',
                  'السقف يُكتب في بطاقة الزبون؛ من لا سقف له لا يتأثر.',
                ),
                _switch(
                  Policy.deliverAll,
                  'كل فاتورة مبيعات تحتاج إذن تسليم',
                  'تظهر في «لم يُسلَّم» كل مبيعات ما بعد تشغيل هذا الخيار حتى تُسلَّم.',
                ),
                _switch(
                  Policy.belowCost,
                  'السماح بالبيع بأقل من الكلفة',
                  'مغلق: يُرفض ترحيل فاتورة فيها مادة سعرها بعد الخصم أقل من كلفتها.',
                ),
                gap(),
                TF(discount, 'أقصى خصم على الفاتورة (%)', num: true),
              ]),
              _group('الصناديق والديون', [
                _switch(
                  Policy.strictLimits,
                  'منع تجاوز رصيد الصندوق أو الدين',
                  'مغلق: تُسجَّل الدفعة ولو لم يكفِ الصندوق، ويُقبل سند أكبر من الدين.',
                ),
                _switch(
                  Policy.deletePosted,
                  'السماح بحذف المستندات المرحّلة والملغاة',
                  'مغلق (المعتمد): المستند المرحّل يُلغى بقيد عكسي ويبقى محفوظاً، ولا تُحذف إلا المسودات. مفتوح: الحذف يزيل القيد من دفتر اليومية وتبقى نسخته في سجل الحركات.',
                ),
                _switch(
                  Policy.closedDay,
                  'السماح بالتعديل على يوم أُغلق صندوقه',
                  'مغلق: لا تدخل ولا تخرج أموال من صندوق بتاريخ يوم جُرد وأُغلق.',
                ),
              ]),
              _group('العمال', [
                _switch(
                  Policy.wageCap,
                  'منع دفع أكثر من أجر العامل المستحق',
                  'مغلق: يُدفع أي مبلغ، وما زاد على أجره يُحسب أجرة إضافية ضمن المصاريف. للدَّين عليه استخدم «سلفة».',
                ),
              ]),
              _group('التواريخ', [
                _switch(
                  Policy.futureDates,
                  'السماح بالتسجيل بتاريخ لاحق لليوم',
                  'لمنع التعديل على الماضي أغلق الفترة من «الصيانة والفترات».',
                ),
              ]),
              _group('الشركاء', [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('الضرائب والغرامات على الشركاء بالتساوي'),
                  subtitle: const Text(
                    'مغلق: تُوزَّع حسب حصة كل شريك.',
                    style: TextStyle(color: C.muted, fontSize: 12),
                  ),
                  value: equalLevies,
                  onChanged: (v) => setState(() => equalLevies = v),
                ),
              ]),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'من يحق له التعديل والحذف: «المستخدمون والصلاحيات». مواعيد النسخ: «النسخ الاحتياطي».',
                  style: TextStyle(color: C.muted),
                ),
              ),
              FilledButton(onPressed: _save, child: const Text('حفظ السياسات')),
            ],
          ),
        ),
      ),
    );
  }
}
