import '../../app/actions.dart';
import '../../core/widgets/unsaved.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/treasury_service.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/commands.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/windows.dart';

Future<bool?> showBatchVoucherDialog(BuildContext c) => Windows.i.open<bool>(
  c,
  title: 'سند مجمّع',
  size: const Size(1000, 760),
  builder: (_) => const BatchVoucherDialog(),
);

class _Row {
  int? target, equipment;
  final amount = TextEditingController();
  final desc = TextEditingController();
  final focus = FocusNode();

  void dispose() {
    amount.dispose();
    desc.dispose();
    focus.dispose();
  }
}

/// One voucher header + an Excel-like grid of lines (account/party, amount,
/// statement). All lines are posted atomically.
class BatchVoucherDialog extends ConsumerStatefulWidget {
  const BatchVoucherDialog({super.key});
  @override
  ConsumerState<BatchVoucherDialog> createState() => _BS();
}

class _BS extends ConsumerState<BatchVoucherDialog>
    with Unsaved<BatchVoucherDialog> {
  String type = 'expense';
  final date = TextEditingController(text: today());
  final rate = TextEditingController(text: '1');
  final note = TextEditingController();
  final key = 'b-${DateTime.now().microsecondsSinceEpoch}';
  List<DRow> boxes = [];
  List<Opt> contacts = [], expTypes = [], machines = [];
  int? boxId;
  String base = 'USD';
  final rows = <_Row>[_Row(), _Row(), _Row()];
  bool loading = true, busy = false;
  final _scroll = ScrollController();

  @override
  void dispose() {
    for (final r in rows) {
      r.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _addRow() {
    final r = _Row();
    setState(() => rows.add(r));
    // a long list does not build its far rows before they are scrolled to
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) r.focus.requestFocus();
      });
    });
  }

  /// Enter on a line's statement goes on to the next line, adding one at the end.
  void _nextRow(int i) {
    if (i == rows.length - 1) {
      _addRow();
    } else {
      rows[i + 1].focus.requestFocus();
    }
  }

  void _removeRow(int i) {
    final r = rows.removeAt(i);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => r.dispose());
  }

  @override
  void initState() {
    super.initState();
    _init().catchError((Object e) {
      if (mounted) toast(context, '$e', error: true);
    });
  }

  Future<void> _init() async {
    final sv = ref.read(servicesProvider);
    base = await sv.accounting.baseCurrency();
    boxes = await sv.db.q('SELECT * FROM cashboxes WHERE active=1 ORDER BY id');
    contacts =
        (await sv.db.q(
              'SELECT id,name,code,phone FROM contacts WHERE active=1 ORDER BY name',
            ))
            .map(
              (r) => Opt(
                r['id']!,
                '${r['name']}',
                null,
                '${r['code']} ${r['phone'] ?? ''}',
              ),
            )
            .toList();
    expTypes = (await sv.db.q(
      'SELECT id,name FROM expense_types WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    machines = (await sv.db.q(
      'SELECT id,name FROM equipment WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    if (boxes.isNotEmpty) boxId = boxes.first['id'] as int;
    await _rate();
    if (!mounted) return;
    setState(() => loading = false);
    markClean();
  }

  String get cur =>
      (boxes.where((b) => b['id'] == boxId).firstOrNull?['currency_code']
          as String?) ??
      base;

  Future<void> _rate() async {
    if (cur == base) {
      rate.text = '1';
    } else {
      final r = await ref.read(servicesProvider).currency.latestRate(cur);
      rate.text = r == null
          ? ''
          : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', '');
    }
    if (mounted) setState(() {});
  }

  int get total => rows.fold(0, (a, r) => a + moneyOf(r.amount));
  List<Opt> get targets => type == 'expense' ? expTypes : contacts;

  @override
  bool get saving => busy;

  @override
  String snapshot() => [
    type,
    date.text,
    rate.text,
    note.text,
    boxId,
    for (final r in rows)
      '${r.target}:${r.equipment}:${r.amount.text}:${r.desc.text}',
  ].join('|');

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    final ok = await guard(context, () async {
      final used = [
        for (final r in rows)
          if (moneyOf(r.amount) > 0 || r.target != null || r.equipment != null) r,
      ];
      if (used.isEmpty) throw AppException('أدخل سطراً واحداً على الأقل');
      final rt = Fx.tryParse(rate.text, Fx.rScale) ?? 0;
      if (rt <= 0) throw AppException('سعر الصرف غير صالح');
      final lines = <VoucherInput>[];
      for (var i = 0; i < used.length; i++) {
        final r = used[i];
        if (r.target == null)
          throw AppException('اختر الحساب في السطر ${i + 1}');
        if (moneyOf(r.amount) <= 0)
          throw AppException('المبلغ في السطر ${i + 1} يجب أن يكون موجباً');
        final d = [
          note.text.trim(),
          r.desc.text.trim(),
        ].where((e) => e.isNotEmpty).join(' - ');
        lines.add(
          VoucherInput(
            type: type,
            date: date.text,
            cashboxId: boxId!,
            amount: moneyOf(r.amount),
            rate: rt,
            contactId: type == 'expense' ? null : r.target,
            expenseTypeId: type == 'expense' ? r.target : null,
            equipmentId: type == 'expense' ? r.equipment : null,
            description: d.isEmpty ? null : d,
            requestKey: '$key-$i',
          ),
        );
      }
      await sv.treasury.createBatch(lines);
    }, ok: 'تم حفظ السند المجمّع');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      ref.read(tickProvider.notifier).bump();
      Navigator.pop(context, true);
    }
  }

  /// F4 in a field brings down what the line above holds in it. Handled even
  /// on the first line, so it never opens the payment voucher from here.
  Widget _down(int i, void Function(_Row above, _Row row) copy, Widget field) =>
      Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) {
          if (e.logicalKey != LogicalKeyboardKey.f4) {
            return KeyEventResult.ignored;
          }
          if (e is KeyDownEvent && i > 0) {
            setState(() => copy(rows[i - 1], rows[i]));
          }
          return KeyEventResult.handled;
        },
        child: field,
      );

  static void _copyText(TextEditingController from, TextEditingController to) {
    to.value = TextEditingValue(
      text: from.text,
      selection: TextSelection.collapsed(offset: from.text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): _save,
          once(LogicalKeyboardKey.escape): closeWindow,
        },
        child: Dialog(
          child: SizedBox(
            width: 960,
            height: 600,
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'سند مجمّع',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        gap(),
                        Row(
                          children: [
                            Expanded(
                              child: DD(
                                label: 'نوع السند',
                                options: const [
                                  Opt('expense', 'مصروفات'),
                                  Opt('receipt', 'قبض من زبائن'),
                                  Opt('payment', 'دفع لموردين'),
                                ],
                                value: type,
                                onChanged: (v) => setState(() {
                                  type = v as String;
                                  for (final r in rows) {
                                    r.target = null;
                                    r.equipment = null;
                                  }
                                }),
                              ),
                            ),
                            gap(),
                            Expanded(child: DateF(date, 'التاريخ')),
                            gap(),
                            Expanded(
                              child: DD(
                                label: 'الصندوق',
                                options: [
                                  for (final b in boxes)
                                    Opt(
                                      b['id']!,
                                      '${b['name']} (${b['currency_code']})',
                                    ),
                                ],
                                value: boxId,
                                onChanged: (v) async {
                                  boxId = v as int?;
                                  await _rate();
                                },
                              ),
                            ),
                            gap(),
                            SizedBox(
                              width: 120,
                              child: TF(
                                rate,
                                'سعر الصرف',
                                num: true,
                                readOnly: cur == base,
                              ),
                            ),
                          ],
                        ),
                        gap(),
                        TF(note, 'بيان عام للسند (يُضاف لكل سطر)'),
                        gap(),
                        Container(
                          color: C.primary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              const SizedBox(
                                width: 28,
                                child: Text(
                                  '#',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  type == 'expense' ? 'حساب المصروف' : 'الحساب',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              if (type == 'expense') ...[
                                gap(),
                                const Expanded(
                                  flex: 3,
                                  child: Text(
                                    'الآلية (اختياري)',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                              gap(),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  'المبلغ ($cur)',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              gap(),
                              const Expanded(
                                flex: 4,
                                child: Text(
                                  'البيان',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                              const SizedBox(width: 40),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ListView.builder(
                            controller: _scroll,
                            itemCount: rows.length,
                            itemBuilder: (_, i) {
                              final r = rows[i];
                              return Padding(
                                key: ObjectKey(r),
                                padding: const EdgeInsets.only(top: 6),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 28,
                                      child: Text('${i + 1}'),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      key: ValueKey('batch-account-$i'),
                                      child: _down(
                                        i,
                                        (a, b) => b.target = a.target,
                                        Picker(
                                          label: '',
                                          options: targets,
                                          value: r.target,
                                          focusNode: r.focus,
                                          autofocus: i == 0 && rows.length == 3,
                                          onChanged: (o) => setState(
                                            () => r.target = o?.id as int?,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (type == 'expense') ...[
                                      gap(),
                                      Expanded(
                                        flex: 3,
                                        key: ValueKey('batch-equipment-$i'),
                                        child: _down(
                                          i,
                                          (a, b) => b.equipment = a.equipment,
                                          Picker(
                                            label: '',
                                            options: machines,
                                            value: r.equipment,
                                            onChanged: (o) => setState(
                                              () =>
                                                  r.equipment = o?.id as int?,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                    gap(),
                                    Expanded(
                                      flex: 2,
                                      key: ValueKey('batch-amount-$i'),
                                      child: _down(
                                        i,
                                        (a, b) => _copyText(a.amount, b.amount),
                                        TF(
                                          r.amount,
                                          '',
                                          num: true,
                                          onChanged: (_) => setState(() {}),
                                        ),
                                      ),
                                    ),
                                    gap(),
                                    Expanded(
                                      flex: 4,
                                      key: ValueKey('batch-desc-$i'),
                                      child: _down(
                                        i,
                                        (a, b) => _copyText(a.desc, b.desc),
                                        TF(
                                          r.desc,
                                          '',
                                          onSubmit: () => _nextRow(i),
                                        ),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 40,
                                      child: IconButton(color: Act.delete.ink, 
                                        icon: const Icon(Icons.close, size: 18),
                                        onPressed: rows.length <= 1
                                            ? null
                                            : () => _removeRow(i),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                        gap(),
                        Row(
                          children: [
                            OutlinedButton.icon(style: Act.add.quiet, 
                              onPressed: _addRow,
                              icon: const Icon(Icons.add),
                              label: const Text('سطر جديد'),
                            ),
                            gap(),
                            const Text(
                              'F4: نسخ من السطر الأعلى',
                              style: TextStyle(color: C.muted, fontSize: 12),
                            ),
                            gap(),
                            Expanded(
                              child: Text(
                                'الإجمالي: ${fmtMoney(total, cur)} $cur',
                                textAlign: TextAlign.end,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            gap(16),
                            TextButton(style: Act.close.quiet, 
                              onPressed: busy ? null : closeWindow,
                              child: const Text('إغلاق (Esc)'),
                            ),
                            gap(),
                            BusyButton(
                              busy: busy,
                              onPressed: busy ? null : _save,
                              icon: Icons.check,
                              label: 'حفظ (Ctrl+S)',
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
}
