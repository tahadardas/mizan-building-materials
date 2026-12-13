import 'commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../app/view_memory.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import 'common.dart';
import 'fields.dart';
import 'grid.dart';
import 'paged.dart';
import 'screen_keys.dart';

enum FT { text, multiline, int_, money, qty, bool_, select, date }

class FieldSpec {
  const FieldSpec(
    this.key,
    this.label, {
    this.type = FT.text,
    this.options,
    this.optionsSql,
    this.required = false,
    this.def,
    this.lockOnEdit = false,
  });
  final String key, label;
  final FT type;
  final List<Opt>? options;
  final String? optionsSql; // columns: v, l
  final bool required, lockOnEdit;
  final Object? def;
}

class MasterConfig {
  const MasterConfig({
    required this.title,
    required this.table,
    required this.module,
    required this.cols,
    required this.fields,
    this.orderBy = 'id',
    this.searchCols = const ['name'],
    this.sql,
    this.keyCol = 'id',
    this.extra,
  });
  final String title, table, module, orderBy, keyCol;
  final List<Col> cols;
  final List<FieldSpec> fields;
  final List<String> searchCols;
  final String? sql; // custom select (must include id, active)
  final List<MenuAct> Function(BuildContext ctx, VoidCallback reload)? extra;
}

class MasterScreen extends ConsumerStatefulWidget {
  const MasterScreen(this.cfg, {super.key});
  final MasterConfig cfg;
  @override
  ConsumerState<MasterScreen> createState() => _S();
}

class _S extends ConsumerState<MasterScreen> {
  late final kept = Kept(ref, 'master:${widget.cfg.table}');
  late final q = kept.text('q');
  final deb = Debouncer();
  final searchFocus = FocusNode();
  int stamp = 0;
  late bool showInactive = kept.get('inactive', false);

  /// SQL (without LIMIT) and arguments of the current search; searching runs
  /// over every record, paging only limits what is shown.
  (String, List<Object?>) _query() {
    final c = widget.cfg;
    final base = c.sql ?? 'SELECT * FROM ${c.table}';
    final where = <String>[];
    final args = <Object?>[];
    if (q.text.trim().isNotEmpty) {
      where.add('(${c.searchCols.map((s) => '$s LIKE ?').join(' OR ')})');
      args.addAll(c.searchCols.map((_) => '%${q.text.trim()}%'));
    }
    if (!showInactive) where.add('active=1');
    return (
      'SELECT * FROM ($base) ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} ORDER BY ${c.orderBy}',
      args,
    );
  }

  void reload() => setState(() => stamp++);

  @override
  void dispose() {
    deb.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  Future<void> _edit(DRow? r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _MasterForm(widget.cfg, r),
    );
    if (ok == true) reload();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cfg;
    final sv = ref.watch(servicesProvider);
    final s = ref.watch(sessionProvider)!;
    return ScreenKeys(
      search: searchFocus,
      onNew: s.can('${c.module}:add') ? () => _edit(null) : null,
      child: Column(
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: TextField(
                  controller: q,
                  focusNode: searchFocus,
                  onChanged: (_) => deb(reload),
                  decoration: const InputDecoration(
                    hintText: 'بحث... (Ctrl+F)',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                ),
              ),
              FilterChip(
                label: const Text('إظهار الموقوف'),
                selected: showInactive,
                onSelected: (v) {
                  showInactive = v;
                  kept.set('inactive', v);
                  reload();
                },
              ),
              if (s.can('${c.module}:add'))
                FilledButton.icon(
                  onPressed: () => _edit(null),
                  icon: const Icon(Icons.add),
                  label: Text('إضافة ${c.title} (Ctrl+N)'),
                ),
            ],
          ),
          gap(),
          Expanded(
            child: PagedBox(
              query: sv.db.q,
              sql: _query().$1,
              args: _query().$2,
              stamp: stamp,
              builder: (_, rows) => DataGrid(
                copyModule: c.module,
                cols: c.cols,
                rows: rows,
                onOpen: s.can('${c.module}:edit') ? _edit : null,
                menu: [
                  if (s.can('${c.module}:edit'))
                    MenuAct('تعديل', _edit, icon: Icons.edit, cmd: Cmd.edit),
                  ...?c.extra?.call(context, reload),
                  if (s.can('${c.module}:edit'))
                    MenuAct('إيقاف / تفعيل', (r) async {
                      final cur = r['active'] == 1;
                      await guard(
                        context,
                        () => sv.master.setActive(
                          c.table,
                          c.module,
                          r[c.keyCol]!,
                          !cur,
                        ),
                        ok: cur ? 'تم الإيقاف' : 'تم التفعيل',
                      );
                      reload();
                    }, icon: Icons.toggle_on),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MasterForm extends ConsumerStatefulWidget {
  const _MasterForm(this.cfg, this.row);
  final MasterConfig cfg;
  final DRow? row;
  @override
  ConsumerState<_MasterForm> createState() => _FS();
}

class _FS extends ConsumerState<_MasterForm> {
  final ctl = <String, TextEditingController>{};
  final vals = <String, Object?>{};
  final opts = <String, List<Opt>>{};
  bool loading = true, busy = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final db = ref.read(servicesProvider).db;
    for (final f in widget.cfg.fields) {
      final cur = widget.row?[f.key] ?? (widget.row == null ? f.def : null);
      vals[f.key] = cur;
      if (f.optionsSql != null) {
        opts[f.key] = (await db.q(
          f.optionsSql!,
        )).map((r) => Opt(r['v']!, '${r['l']}')).toList();
      } else if (f.options != null) {
        opts[f.key] = f.options!;
      }
      String t = '';
      if (cur != null) {
        t = switch (f.type) {
          FT.money => Fx.fmt(
            cur as int,
            Fx.mScale,
            trim: true,
          ).replaceAll(',', ''),
          FT.qty => Fx.fmt(
            cur as int,
            Fx.qScale,
            trim: true,
          ).replaceAll(',', ''),
          _ => '$cur',
        };
      }
      ctl[f.key] = TextEditingController(text: t);
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _save() async {
    if (busy) return;
    final sv = ref.read(servicesProvider);
    final out = <String, Object?>{};
    final editing = widget.row != null;
    for (final f in widget.cfg.fields) {
      if (editing && f.lockOnEdit) continue;
      final t = ctl[f.key]!.text.trim();
      switch (f.type) {
        case FT.text:
        case FT.multiline:
        case FT.date:
          out[f.key] = t.isEmpty ? null : t;
        case FT.int_:
          out[f.key] = t.isEmpty ? null : int.tryParse(t.replaceAll(',', ''));
        case FT.money:
          out[f.key] = Fx.tryParse(t, Fx.mScale) ?? (t.isEmpty ? 0 : null);
        case FT.qty:
          out[f.key] = Fx.tryParse(t, Fx.qScale) ?? (t.isEmpty ? 0 : null);
        case FT.bool_:
          out[f.key] = vals[f.key] == true || vals[f.key] == 1 ? 1 : 0;
        case FT.select:
          out[f.key] = vals[f.key];
      }
      if (f.required &&
          (out[f.key] == null ||
              (out[f.key] is String && (out[f.key] as String).isEmpty))) {
        toast(context, 'الحقل مطلوب: ${f.label}', error: true);
        return;
      }
      if ((f.type == FT.money || f.type == FT.qty || f.type == FT.int_) &&
          t.isNotEmpty &&
          out[f.key] == null) {
        toast(context, 'قيمة غير صحيحة: ${f.label}', error: true);
        return;
      }
    }
    setState(() => busy = true);
    final c = widget.cfg;
    final ok = await guard(
      context,
      () =>
          sv.master.save(c.table, c.module, widget.row?[c.keyCol] as int?, out),
      ok: 'تم الحفظ',
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cfg;
    return KeyScope(
      bindings: {
        once(LogicalKeyboardKey.keyS, control: true): _save,
        once(LogicalKeyboardKey.escape): () => Navigator.pop(context),
      },
      child: Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: loading
              ? const SizedBox(
                  height: 160,
                  child: Center(child: CircularProgressIndicator()),
                )
              : Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        widget.row == null
                            ? 'إضافة ${c.title}'
                            : 'تعديل ${c.title}',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: C.primary,
                        ),
                      ),
                      gap(14),
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              for (final f in c.fields) ...[_field(f), gap(10)],
                            ],
                          ),
                        ),
                      ),
                      gap(8),
                      Row(
                        children: [
                          FilledButton(
                            onPressed: busy ? null : _save,
                            child: const Text('حفظ (Ctrl+S)'),
                          ),
                          gap(),
                          OutlinedButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('إغلاق'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _field(FieldSpec f) {
    final locked = widget.row != null && f.lockOnEdit;
    switch (f.type) {
      case FT.bool_:
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(f.label),
          value: vals[f.key] == true || vals[f.key] == 1,
          onChanged: (v) => setState(() => vals[f.key] = v),
        );
      case FT.select:
        return IgnorePointer(
          ignoring: locked,
          child: DD(
            label: f.label,
            options: opts[f.key] ?? [],
            value: vals[f.key],
            allowNone: !f.required,
            onChanged: (v) => setState(() => vals[f.key] = v),
          ),
        );
      case FT.date:
        return DateF(ctl[f.key]!, f.label);
      case FT.multiline:
        return TF(ctl[f.key]!, f.label, lines: 3);
      case FT.money:
      case FT.qty:
      case FT.int_:
        return TF(ctl[f.key]!, f.label, num: true, readOnly: locked);
      default:
        return TF(ctl[f.key]!, f.label, readOnly: locked);
    }
  }
}
