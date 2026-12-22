// Deleting an invoice or a voucher from any screen: one question, one message.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/common.dart';

/// Asks, then deletes [kind] ('invoice' or 'voucher') number [label].
/// True when it was deleted.
Future<bool> deleteDocument(
  BuildContext context,
  WidgetRef ref,
  String kind,
  int id,
  String label,
) async {
  final what = kind == 'voucher' ? 'السند' : 'الفاتورة';
  if (!await confirm(
    context,
    'حذف $what $label؟ سيُلغى أثره على الأرصدة والمخزون ويُنقل إلى سلة المحذوفات.',
    yes: 'حذف',
  )) {
    return false;
  }
  if (!context.mounted) return false;
  final sv = ref.read(servicesProvider);
  final ok = await guard(
    context,
    () => kind == 'voucher' ? sv.treasury.delete(id) : sv.trading.delete(id),
    ok: 'تم الحذف ونقله إلى سلة المحذوفات',
  );
  if (ok) ref.read(tickProvider.notifier).bump();
  return ok;
}
