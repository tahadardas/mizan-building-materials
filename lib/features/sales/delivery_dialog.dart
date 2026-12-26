import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/accounting/delivery.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/windows.dart';

/// Hand goods of a sale over: quantities, who received them, who drove.
Future<bool> showDeliveryDialog(BuildContext context, int invoiceId) async {
  final sv = ProviderScope.containerOf(context).read(servicesProvider);
  context = Windows.i.stable(context);
  final canCancel = sv.session!.can('sales:cancel');
  late List<DeliveryLine> lines;
  late List<DRow> notes;
  try {
    lines = await sv.delivery.lines(invoiceId);
    notes = await sv.delivery.notes(invoiceId);
  } catch (e) {
    if (context.mounted) toast(context, '$e', error: true);
    return false;
  }
  String plain(int v) => Fx.fmt(v, Fx.qScale, trim: true).replaceAll(',', '');
  final qty = {
    for (final l in lines)
      l.productId: TextEditingController(
        text: l.left > 0 ? plain(l.inUnit(l.left)) : '0',
      ),
  };
  final date = TextEditingController(text: today()),
      receiver = TextEditingController(),
      driver = TextEditingController(),
      vehicle = TextEditingController();
  int? made;
  if (!context.mounted) return false;
  final ok = await formDialog(
    context,
    'إذن تسليم مواد',
    window: true,
    windowKey: 'delivery:$invoiceId',
    ok: 'حفظ وطباعة',
    width: 620,
    (set) => [
      for (final l in lines)
        Row(
          children: [
            Expanded(
              child: Text(
                '${l.name} — المتبقي ${Fx.qty(l.inUnit(l.left))} ${l.unit}',
              ),
            ),
            gap(),
            SizedBox(
              width: 150,
              child: TF(qty[l.productId]!, 'يُسلَّم الآن', num: true),
            ),
          ],
        ),
      TF(receiver, 'اسم المستلم'),
      Row(
        children: [
          Expanded(child: TF(driver, 'السائق')),
          gap(),
          Expanded(child: TF(vehicle, 'رقم السيارة')),
        ],
      ),
      DateF(date, 'التاريخ'),
      const Text(
        'إن لم يستلم الزبون شيئاً الآن ضع الكميات صفراً، فتُسجَّل الفاتورة ضمن «لم يُسلَّم».',
      ),
      for (final n in notes)
        Row(
          children: [
            Expanded(
              child: Text(
                'إذن ${n['fiscal_year']}-${n['number']} • ${n['date']} • ${n['receiver']}',
              ),
            ),
            IconButton(color: Act.print.ink, 
              tooltip: 'طباعة الإذن',
              icon: const Icon(Icons.print),
              onPressed: () async {
                final doc = await sv.delivery.document(
                  invoiceId,
                  n['id'] as int,
                );
                if (context.mounted) await showDocPreview(context, doc);
              },
            ),
            if (canCancel)
              IconButton(color: Act.delete.ink, 
                tooltip: 'إلغاء الإذن',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  if (!await confirm(context, 'إلغاء إذن التسليم؟')) return;
                  await sv.delivery.cancel(n['id'] as int);
                  notes = await sv.delivery.notes(invoiceId);
                  lines = await sv.delivery.lines(invoiceId);
                  set(() {});
                },
              ),
          ],
        ),
    ],
    () async {
      made = await sv.delivery.create(
        invoiceId: invoiceId,
        date: date.text.trim(),
        receiver: receiver.text,
        driver: driver.text,
        vehicle: vehicle.text,
        quantities: {
          for (final l in lines)
            l.productId: l.toBase(qtyOf(qty[l.productId]!)),
        },
      );
    },
  );
  if (ok && made != null) {
    final doc = await sv.delivery.document(invoiceId, made!);
    if (context.mounted) await showDocPreview(context, doc);
  }
  return ok;
}
