import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import 'statements.dart';

/// The figures and names the books do not hold, saved per fiscal year.
Future<bool> showTaxDialog(
  BuildContext context,
  WidgetRef ref,
  int year,
) async {
  final sv = ref.read(servicesProvider);
  final base = await sv.accounting.baseCurrency();
  final texts = <String, TextEditingController>{};
  Future<TextEditingController> field(String key) async => texts[key] =
      TextEditingController(text: await sv.accounting.setting(key));

  for (final k in ['rate', 'exempt', ...TaxForm.amountKeys.keys]) {
    await field('tax.$year.$k');
  }
  for (final k in TaxForm.taxpayerKeys.keys) {
    await field('tax.$k');
  }
  if (base != 'SYP' && texts['tax.$year.rate']!.text.isEmpty) {
    // suggest the rate in force at the end of the year
    final r = await sv.currency.rateOn('SYP', '$year-12-31');
    if (r != null && r > 0) {
      texts['tax.$year.rate']!.text = (10000000000 / r).toStringAsFixed(2);
    }
  }
  var basis = TaxBasis.of(await sv.accounting.setting('tax.$year.basis')).id;
  var spouse = await sv.accounting.setting('tax.$year.spouse') == '1';
  var children = await sv.accounting.setting('tax.$year.children') == '1';
  if (!context.mounted) return false;

  Widget money(String key, String label, {String? hint}) =>
      TF(texts['tax.$year.$key']!, label, num: true, hint: hint);

  return formDialog(
    context,
    'بيانات البيان الضريبي $year',
    (set) => [
      for (final e in TaxForm.taxpayerKeys.entries) ...[
        TF(texts['tax.${e.key}']!, e.value),
        gap(),
      ],
      DD(
        label: 'أساس الاحتساب',
        options: [for (final b in TaxBasis.all) Opt(b.id, b.label)],
        value: basis,
        onChanged: (v) => set(() => basis = v as String),
      ),
      gap(),
      if (base != 'SYP') ...[
        money('rate', 'سعر 1 $base بالليرة السورية الجديدة'),
        gap(),
      ],
      money(
        'exempt',
        'الحد المعفى (ل.س)',
        hint: 'اتركه فارغاً: ${TaxBasis.of(basis).defaultExempt}',
      ),
      gap(),
      for (final e in TaxForm.amountKeys.entries) ...[
        money(e.key, e.value),
        gap(),
      ],
      if (TaxBasis.of(basis).family) ...[
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('إعفاء الزوج/الزوجة (ليس مكلفاً)'),
          value: spouse,
          onChanged: (v) => set(() => spouse = v == true),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('إعفاء الأولاد'),
          value: children,
          onChanged: (v) => set(() => children = v == true),
        ),
      ],
    ],
    () async {
      for (final e in texts.entries) {
        await sv.accounting.setSetting(e.key, e.value.text.trim());
      }
      await sv.accounting.setSetting('tax.$year.basis', basis);
      await sv.accounting.setSetting('tax.$year.spouse', spouse ? '1' : '0');
      await sv.accounting.setSetting(
        'tax.$year.children',
        children ? '1' : '0',
      );
    },
  );
}
