import 'depreciation_tab.dart';
import '../reports/delete_doc.dart';
import '../../core/excavation.dart';
import '../../core/fixed.dart';
import '../../core/widgets/paged.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import '../reports/doc_opener.dart';
import 'equipment_dialogs.dart';
import '../accounting/entry_dialog.dart';

class EquipmentScreen extends ConsumerWidget {
  const EquipmentScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.equipment,
    tabs: [
      ('بطاقات الآليات', MasterScreen(_cfg)),
      (
        'النقلات (F8)',
        _List(
          key: const ValueKey('trips'),
          title: 'نقلة جديدة',
          add: showTripDialog,
          sql:
              "SELECT t.*, e.name ename, p.name pname, COALESCE(i.fiscal_year||'-'||i.number, s.fiscal_year||'-'||s.number,'') inv FROM equipment_trips t JOIN equipment e ON e.id=t.equipment_id LEFT JOIN products p ON p.id=t.product_id LEFT JOIN invoices i ON i.id=t.purchase_invoice_id LEFT JOIN invoices s ON s.id=t.sale_invoice_id WHERE t.stock_state<>'cancelled' ORDER BY t.date DESC,t.id DESC",
          cols: [
            const Col('التاريخ', 'date'),
            const Col('الآلية', 'ename'),
            Col(
              'النوع',
              'kind',
              fmt: (r) => r['kind'] == 'inbound'
                  ? 'من المقلع إلى المركز'
                  : 'من المركز إلى الزبون',
            ),
            const Col('المقلع', 'quarry'),
            const Col('المادة', 'pname'),
            const Col('النقلات', 'trips_count', type: CT.int_),
            const Col('الكمية', 'qty_actual', type: CT.qty),
            const Col(
              'تكلفة النقلة',
              'trip_cost',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col('السائق', 'driver'),
            const Col('الفاتورة', 'inv'),
          ],
        ),
      ),
      (
        'ساعات التشغيل',
        _List(
          key: const ValueKey('hours'),
          title: 'تسجيل ساعات',
          add: showHoursDialog,
          sql:
              'SELECT h.*, e.name ename FROM equipment_hours h JOIN equipment e ON e.id=h.equipment_id ORDER BY h.date DESC,h.id DESC',
          cols: const [
            Col('التاريخ', 'date'),
            Col('الآلية', 'ename'),
            Col('الساعات', 'hours', type: CT.qty),
            Col('ملاحظات', 'notes', flex: 3),
          ],
        ),
      ),
      (
        'المصاريف',
        _List(
          key: const ValueKey('exp'),
          title: 'مصروف جديد',
          add: showEquipExpenseDialog,
          cancelType: 'exp',
          sql:
              "SELECT x.*, e.name ename, c.name party FROM equipment_expenses x JOIN equipment e ON e.id=x.equipment_id LEFT JOIN contacts c ON c.id=x.contact_id WHERE x.number>0 ORDER BY x.date DESC,x.id DESC",
          cols: [
            Col('الرقم', 'number', fmt: docNo),
            const Col('التاريخ', 'date'),
            const Col('الآلية', 'ename'),
            Col(
              'النوع',
              'kind',
              fmt: (r) =>
                  const {
                    'fuel': 'مازوت',
                    'oil': 'زيوت',
                    'maintenance': 'صيانة',
                    'parts': 'قطع غيار',
                    'other': 'أخرى',
                  }[r['kind']] ??
                  '${r['kind']}',
            ),
            const Col('الليترات', 'liters', type: CT.qty),
            const Col(
              'المبلغ',
              'amount',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col('العملة', 'currency_code'),
            Col(
              'الدفع',
              'payment',
              fmt: (r) =>
                  r['payment'] == 'cash' ? 'نقدي' : 'آجل: ${r['party'] ?? ''}',
            ),
            const Col('الحالة', 'status', type: CT.status),
          ],
        ),
      ),
      (
        'الصيانة وغيار الزيت',
        _List(
          key: const ValueKey('job'),
          title: 'صيانة جديدة',
          add: showMaintenanceDialog,
          cancelType: 'exp',
          sql:
              "SELECT x.*, e.name ename, c.name party, b.name box FROM equipment_expenses x JOIN equipment e ON e.id=x.equipment_id LEFT JOIN contacts c ON c.id=x.contact_id LEFT JOIN cashboxes b ON b.id=x.cashbox_id WHERE x.number>0 AND x.kind IN ('oil','maintenance','parts') ORDER BY x.date DESC,x.id DESC",
          cols: [
            Col('الرقم', 'number', fmt: docNo),
            const Col('التاريخ', 'date'),
            const Col('الآلية', 'ename'),
            Col(
              'النوع',
              'kind',
              fmt: (r) =>
                  const {
                    'oil': 'غيار زيت',
                    'maintenance': 'صيانة',
                    'parts': 'قطع غيار',
                  }[r['kind']] ??
                  '${r['kind']}',
            ),
            const Col('من قام بها', 'done_by'),
            const Col('المركز / الميكانيكي', 'workshop', flex: 2),
            const Col('القطع المستبدلة', 'parts_note', flex: 2),
            const Col(
              'أجرة اليد',
              'labor',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col(
              'ثمن القطع',
              'parts',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col(
              'الإجمالي',
              'amount',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col('العملة', 'currency_code'),
            Col(
              'الدفع',
              'payment',
              fmt: (r) => r['payment'] == 'cash'
                  ? '${r['box'] ?? 'نقدي'}'
                  : 'آجل: ${r['party'] ?? ''}',
            ),
            const Col('فاتورة المركز', 'bill_no'),
            const Col('الحالة', 'status', type: CT.status),
          ],
        ),
      ),
      (
        'تأجير التركس',
        _List(
          key: const ValueKey('rent'),
          title: 'فاتورة تأجير',
          add: showRentalDialog,
          cancelType: 'rental',
          sql:
              "SELECT r.*, e.name ename, c.name party FROM equipment_rentals r JOIN equipment e ON e.id=r.equipment_id LEFT JOIN contacts c ON c.id=r.contact_id WHERE r.number>0 ORDER BY r.date DESC,r.id DESC",
          cols: [
            Col('الرقم', 'number', fmt: docNo),
            const Col('التاريخ', 'date'),
            const Col('الآلية', 'ename'),
            Col(
              'الزبون',
              'party',
              flex: 2,
              fmt: (r) => '${r['party'] ?? 'نقدي'}',
            ),
            const Col('الموقع', 'site'),
            Col(
              'الساعات',
              'hours',
              fmt: (r) => parseExcavationNote(r['notes'] as String?) != null
                  ? ''
                  : Fx.qty(r['hours'] as int),
            ),
            Col(
              'الحجم م³',
              'hours',
              fmt: (r) => parseExcavationNote(r['notes'] as String?) != null
                  ? Fx.qty(r['hours'] as int)
                  : '',
            ),
            const Col(
              'السعر',
              'hour_rate',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col(
              'الإجمالي',
              'total',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col(
              'المدفوع',
              'paid',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col(
              'المتبقي',
              'remaining',
              type: CT.money,
              curKey: 'currency_code',
            ),
            const Col('الحالة', 'status', type: CT.status),
          ],
        ),
      ),
      ('الإهلاك', const DepreciationTab()),
    ],
  );
}

const _cfg = MasterConfig(
  title: 'آلية',
  table: 'equipment',
  module: 'equipment',
  orderBy: 'code',
  searchCols: ['name', 'code', 'plate'],
  cols: [
    Col('الرمز', 'code'),
    Col('الآلية', 'name', flex: 2),
    Col('النوع', 'type'),
    Col('الموديل', 'model'),
    Col('اللوحة', 'plate'),
    Col('السائق', 'driver'),
    Col('سعر الساعة', 'rental_rate', type: CT.money, curKey: 'rental_currency'),
  ],
  fields: [
    FieldSpec('code', 'الرمز', required: true),
    FieldSpec('name', 'اسم الآلية', required: true),
    FieldSpec('type', 'النوع'),
    FieldSpec('model', 'الموديل'),
    FieldSpec('plate', 'رقم اللوحة (اختياري)'),
    FieldSpec('driver', 'السائق'),
    FieldSpec('capacity_m3', 'السعة (م³)', type: FT.qty),
    FieldSpec('bucket_capacity', 'سعة قشاطة التركس (م³)', type: FT.qty),
    FieldSpec('rental_rate', 'سعر ساعة التأجير', type: FT.money),
    FieldSpec(
      'rental_currency',
      'عملة التأجير',
      type: FT.select,
      optionsSql: 'SELECT code v, code l FROM currencies WHERE active=1',
    ),
    FieldSpec('notes', 'ملاحظات', type: FT.multiline),
  ],
);

class _List extends ConsumerStatefulWidget {
  const _List({
    super.key,
    required this.title,
    required this.add,
    required this.sql,
    required this.cols,
    this.cancelType,
  });
  final String title, sql;
  final Future<bool> Function(BuildContext) add;
  final List<Col> cols;
  final String? cancelType;
  @override
  ConsumerState<_List> createState() => _LS();
}

class _LS extends ConsumerState<_List> {
  int stamp = 0;

  void reload() {
    // a window may close after its list is gone
    if (mounted) setState(() => stamp++);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    return Column(
      children: [
        Row(
          children: [
            const Spacer(),
            if ((s.can('equipment.trips') ||
                s.can('equipment.hours') ||
                s.can('equipment.expenses') ||
                s.can('equipment.rentals')))
              FilledButton.icon(
                onPressed: () async {
                  if (await widget.add(context)) reload();
                },
                icon: const Icon(Icons.add),
                label: Text(widget.title),
              ),
          ],
        ),
        gap(),
        Expanded(
          child: PagedBox(
            upward: true,
            query: ref.read(servicesProvider).db.q,
            sql: widget.sql,
            stamp: stamp,
            builder: (_, rows) => DataGrid(
              copyModule: 'equipment',
              empty: 'لا سجلات بعد. أضف أول سجل بالزر أعلاه',
              onOpen: (r) async {
                final k = switch ((widget.key as ValueKey?)?.value) {
                  'trips' => 'trip',
                  'exp' || 'job' => 'equip_exp',
                  'rent' => 'rental',
                  _ => null,
                };
                if ((widget.key as ValueKey?)?.value == 'hours') {
                  if (s.can('equipment.hours') &&
                      await showHoursDialog(context, row: r)) {
                    reload();
                  }
                  return;
                }
                if (k == null) return;
                if (await openDocument(context, ref, '$k:${r['id']}')) reload();
              },
              cols: widget.cols,
              rows: rows,
              menu: [
                if ((widget.key as ValueKey?)?.value == 'hours' &&
                    s.can('equipment.hours')) ...[
                  MenuAct('تعديل', (r) async {
                    if (await showHoursDialog(context, row: r)) reload();
                  }, icon: Icons.edit_outlined),
                  MenuAct('حذف', (r) async {
                    if (!await confirm(
                      context,
                      'حذف ساعات ${r['ename']} بتاريخ ${r['date']}؟',
                    )) {
                      return;
                    }
                    if (!context.mounted) return;
                    final ok = await guard(
                      context,
                      () => ref
                          .read(servicesProvider)
                          .equipment
                          .deleteHours(r['id'] as int),
                      ok: 'تم الحذف',
                    );
                    if (ok) {
                      ref.read(tickProvider.notifier).bump();
                      reload();
                    }
                  }, icon: Icons.delete_outline),
                ],
                if ((widget.key as ValueKey?)?.value == 'trips' &&
                    s.can('equipment.trips'))
                  MenuAct('حذف', (r) async {
                    if (await deleteDocument(
                      context,
                      ref,
                      'trip',
                      r['id'] as int,
                      '${r['ename']} ${r['date']}',
                    )) {
                      reload();
                    }
                  }, icon: Icons.delete_outline),
                if (widget.cancelType != null && s.can('equipment:cancel'))
                  MenuAct('حذف', (r) async {
                    if (await deleteDocument(
                      context,
                      ref,
                      widget.cancelType == 'rental' ? 'rental' : 'equip_exp',
                      r['id'] as int,
                      docNo(r),
                    )) {
                      reload();
                    }
                  }, icon: Icons.delete_outline),
                if ((widget.key as ValueKey?)?.value == 'trips' &&
                    s.can('equipment.trips'))
                  MenuAct(
                    'إلغاء النقلة',
                    (r) async {
                      if (!await confirm(
                        context,
                        'إلغاء نقلة ${r['ename']} بتاريخ ${r['date']}؟',
                      )) {
                        return;
                      }
                      if (!context.mounted) return;
                      final ok = await guard(
                        context,
                        () => ref
                            .read(servicesProvider)
                            .equipment
                            .cancelTrip(r['id'] as int, 'إلغاء يدوي'),
                        ok: 'تم الإلغاء',
                      );
                      if (ok) {
                        ref.read(tickProvider.notifier).bump();
                        reload();
                      }
                    },
                    icon: Icons.block,
                    when: (r) => r['stock_state'] != 'cancelled',
                  ),
                if (widget.cancelType != null && s.can('reports.financial'))
                  MenuAct(
                    'القيد المحاسبي',
                    (r) => showEntries(
                      context,
                      ref,
                      '${widget.cancelType == 'rental' ? 'rental' : 'equip_exp'}:${r['id']}',
                    ),
                    icon: Icons.account_tree_outlined,
                  ),
                if (widget.cancelType != null && s.can('equipment:cancel'))
                  MenuAct(
                    'إلغاء المستند',
                    (r) async {
                      if (!await confirm(context, 'إلغاء المستند ${docNo(r)}؟'))
                        return;
                      if (!context.mounted) return;
                      final sv = ref.read(servicesProvider);
                      final ok = await guard(
                        context,
                        () => widget.cancelType == 'rental'
                            ? sv.equipment.cancelRental(
                                r['id'] as int,
                                'إلغاء يدوي',
                              )
                            : sv.equipment.cancelExpense(
                                r['id'] as int,
                                'إلغاء يدوي',
                              ),
                        ok: 'تم الإلغاء',
                      );
                      if (ok) {
                        ref.read(tickProvider.notifier).bump();
                        reload();
                      }
                    },
                    icon: Icons.block,
                    when: (r) => r['status'] == 'posted',
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
