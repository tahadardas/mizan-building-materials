// Deleting a document from any screen: one question, one message.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/policies.dart';
import '../../core/widgets/common.dart';

/// Posted documents are cancelled, not deleted: a delete action is offered only
/// where it can succeed.
final deletePostedProvider = FutureProvider<bool>((ref) async {
  ref.watch(tickProvider);
  final sv = ref.watch(servicesProvider);
  return await sv.accounting.setting(Policy.deletePosted, '0') == '1';
});

bool mayDelete(WidgetRef ref) => ref.watch(deletePostedProvider).value ?? false;

const _names = {
  'invoice': 'الفاتورة',
  'voucher': 'السند',
  'trip': 'النقلة',
  'rental': 'مستند التأجير',
  'equip_exp': 'مصروف الآلية',
  'payroll': 'كشف الأجور',
  'custody': 'حركة العهدة',
  'stock_count': 'الجرد',
};

/// Asks, then deletes [kind] (a key of the names above) number [label].
/// True when it was deleted.
Future<bool> deleteDocument(
  BuildContext context,
  WidgetRef ref,
  String kind,
  int id,
  String label, {
  bool forGood = false,
}) async {
  final what = _names[kind]!;
  if (!await confirm(
    context,
    forGood
        ? 'حذف $what $label نهائياً؟ سيزول من الصندوق والكشوف والتقارير ولا يمكن استرجاعه. يبقى سطر به في سلة المحذوفات للاطلاع فقط.'
        : 'حذف $what $label؟ سيُلغى أثره على الأرصدة والمخزون ويُنقل إلى سلة المحذوفات.',
    yes: 'حذف',
  )) {
    return false;
  }
  if (!context.mounted) return false;
  final sv = ref.read(servicesProvider);
  final ok = await guard(
    context,
    () => switch (kind) {
      'invoice' => sv.trading.delete(id),
      'voucher' => sv.treasury.delete(id),
      'payroll' => sv.payroll.delete(id),
      'custody' => sv.custody.delete(id),
      'stock_count' => sv.inventory.deleteCount(id),
      _ => sv.equipment.deleteDoc(kind, id),
    },
    ok: 'تم الحذف ونقله إلى سلة المحذوفات',
  );
  if (ok) ref.read(tickProvider.notifier).bump();
  return ok;
}
