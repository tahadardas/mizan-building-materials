import '../../app/actions.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/window_title.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/backup/backup_service.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/grid.dart';

class UsersTab extends ConsumerStatefulWidget {
  const UsersTab({super.key});
  @override
  ConsumerState<UsersTab> createState() => _US();
}

class _US extends ConsumerState<UsersTab> {
  late Future<List<DRow>> users, roles;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final db = ref.read(servicesProvider).db;
    users = db.q(
      'SELECT u.*, r.name role FROM users u JOIN roles r ON r.id=u.role_id ORDER BY u.id',
    );
    roles = db.q('SELECT * FROM roles ORDER BY id');
  }

  void reload() => setState(_load);

  Future<void> _newUser() async {
    final sv = ref.read(servicesProvider);
    final rs = (await sv.db.q(
      'SELECT id,name FROM roles WHERE active=1',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    final u = TextEditingController(),
        n = TextEditingController(),
        p = TextEditingController();
    int? role = rs.firstOrNull?.id as int?;
    if (!mounted) return;
    final ok = await formDialog(
      context,
      'مستخدم جديد',
      (set) => [
        TF(u, 'اسم المستخدم'),
        TF(n, 'الاسم الكامل'),
        TF(p, 'كلمة المرور (8 أحرف على الأقل)', obscure: true),
        DD(
          label: 'مجموعة الصلاحيات',
          options: rs,
          value: role,
          onChanged: (v) => set(() => role = v as int?),
        ),
      ],
      () async {
        if (role == null) throw AppException('اختر المجموعة');
        await sv.auth.createUser(u.text, n.text, p.text, role!, by: sv.session);
      },
    );
    if (ok) reload();
  }

  Future<void> _pw(DRow r) async {
    final sv = ref.read(servicesProvider);
    final p = TextEditingController();
    await formDialog(
      context,
      'تغيير كلمة مرور ${r['username']}',
      (_) => [TF(p, 'كلمة المرور الجديدة', obscure: true)],
      () => sv.auth.changePassword(r['id'] as int, p.text, by: sv.session),
    );
  }

  Future<void> _role(DRow r) async {
    final sv = ref.read(servicesProvider);
    final rs = (await sv.db.q(
      'SELECT id,name FROM roles WHERE active=1',
    )).map((x) => Opt(x['id']!, '${x['name']}')).toList();
    int? role = r['role_id'] as int?;
    if (!mounted) return;
    final ok = await formDialog(
      context,
      'تغيير مجموعة ${r['username']}',
      (set) => [
        DD(
          label: 'المجموعة',
          options: rs,
          value: role,
          onChanged: (v) => set(() => role = v as int?),
        ),
      ],
      () async {
        sv.session.need('users:edit');
        await sv.auth.changeRole(r['id'] as int, role!, sv.session!);
      },
    );
    if (ok) reload();
  }

  Future<void> _perms(DRow r) async {
    final sv = ref.read(servicesProvider);
    final cur = (await sv.db.q(
      'SELECT permission FROM role_permissions WHERE role_id=?',
      [r['id']],
    )).map((x) => x['permission'] as String).toSet();
    final locked = r['name'] == 'المدير';
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (_) =>
          _PermDialog(r['name'] as String, cur, locked, (set) async {
            await sv.auth.setRolePermissions(r['id'] as int, set, sv.session!);
          }),
    );
    reload();
  }

  Future<void> _newRole() async {
    final sv = ref.read(servicesProvider);
    final n = TextEditingController();
    final ok = await formDialog(
      context,
      'مجموعة صلاحيات جديدة',
      (_) => [TF(n, 'اسم المجموعة')],
      () async {
        sv.session.need('users:add');
        if (n.text.trim().isEmpty) throw AppException('الاسم مطلوب');
        await sv.db.ins('INSERT INTO roles(name) VALUES(?)', [n.text.trim()]);
        await sv.accounting.audit('create', 'roles', n.text.trim());
      },
    );
    if (ok) reload();
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        flex: 3,
        child: Column(
          children: [
            pageTitle(
              'المستخدمون',
              actions: [
                FilledButton.icon(style: Act.add.filled, 
                  onPressed: _newUser,
                  icon: const Icon(Icons.person_add),
                  label: const Text('مستخدم جديد'),
                ),
              ],
            ),
            Expanded(
              child: AsyncBox<List<DRow>>(
                future: users,
                builder: (_, rows) => DataGrid(
                  copyModule: 'users',
                  cols: const [
                    Col('المستخدم', 'username'),
                    Col('الاسم', 'full_name', flex: 2),
                    Col('المجموعة', 'role'),
                    Col('فعال', 'active', type: CT.bool_),
                  ],
                  rows: rows,
                  menu: [
                    MenuAct('تغيير كلمة المرور', _pw, icon: Icons.password),
                    MenuAct('تغيير المجموعة', _role, icon: Icons.swap_horiz),
                    MenuAct('إيقاف / تفعيل', (r) async {
                      await guard(context, () {
                        final sv = ref.read(servicesProvider);
                        return sv.auth.setUserActive(
                          r['id'] as int,
                          r['active'] != 1,
                          sv.session!,
                        );
                      }, ok: 'تم');
                      reload();
                    }, icon: Icons.toggle_on),
                    MenuAct('تعديل الاسم', (r) async {
                      final name = TextEditingController(
                        text: '${r['full_name'] ?? ''}',
                      );
                      final sv = ref.read(servicesProvider);
                      if (await formDialog(
                        context,
                        'تعديل الاسم',
                        (_) => [TF(name, 'الاسم', autofocus: true)],
                        () => sv.auth.renameUser(
                          r['id'] as int,
                          name.text,
                          sv.session!,
                        ),
                      )) {
                        reload();
                      }
                    }, icon: Icons.edit_outlined),
                    MenuAct('حذف', (r) async {
                      if (!await confirm(
                        context,
                        'حذف المستخدم «${r['username']}»؟',
                        yes: 'حذف',
                      )) {
                        return;
                      }
                      if (!context.mounted) return;
                      final sv = ref.read(servicesProvider);
                      if (await guard(
                        context,
                        () => sv.auth.deleteUser(r['id'] as int, sv.session!),
                        ok: 'تم الحذف',
                      )) {
                        reload();
                      }
                    }, icon: Icons.delete_outline),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      gap(12),
      Expanded(
        flex: 2,
        child: Column(
          children: [
            pageTitle(
              'مجموعات الصلاحيات',
              actions: [
                OutlinedButton.icon(style: Act.add.quiet, 
                  onPressed: _newRole,
                  icon: const Icon(Icons.add),
                  label: const Text('جديدة'),
                ),
              ],
            ),
            Expanded(
              child: AsyncBox<List<DRow>>(
                future: roles,
                builder: (_, rows) => DataGrid(
                  copyModule: 'users',
                  cols: const [
                    Col('المجموعة', 'name', flex: 2),
                    Col('نظامية', 'is_system', type: CT.bool_),
                  ],
                  rows: rows,
                  onOpen: _perms,
                  menu: [
                    MenuAct('تحرير الصلاحيات', _perms, icon: Icons.lock_open),
                  ],
                ),
              ),
            ),
            const Text(
              'انقر مرتين على مجموعة لتحرير صلاحياتها.',
              style: TextStyle(color: C.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    ],
  );
}

class _PermDialog extends StatefulWidget {
  const _PermDialog(this.name, this.initial, this.locked, this.onSave);
  final String name;
  final Set<String> initial;
  final bool locked;
  final Future<void> Function(Set<String>) onSave;
  @override
  State<_PermDialog> createState() => _PDS();
}

class _PDS extends State<_PermDialog> {
  late final Set<String> sel = {...widget.initial};

  @override
  Widget build(BuildContext context) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760, maxHeight: 640),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'صلاحيات: ${widget.name}${widget.locked ? ' (المدير: جميع الصلاحيات ولا تُعدَّل)' : ''}',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: C.primary,
              ),
            ),
            gap(),
            Expanded(
              child: ListView(
                children: [
                  for (final m in Perm.modules.entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 150,
                            child: Text(
                              m.value,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          for (final a in Perm.actions.entries) ...[
                            Checkbox(
                              value: sel.contains('${m.key}:${a.key}'),
                              onChanged: widget.locked
                                  ? null
                                  : (v) => setState(
                                      () => v == true
                                          ? sel.add('${m.key}:${a.key}')
                                          : sel.remove('${m.key}:${a.key}'),
                                    ),
                            ),
                            Text(a.value, style: const TextStyle(fontSize: 12)),
                          ],
                        ],
                      ),
                    ),
                  const Divider(),
                  for (final e in Perm.extras.entries)
                    CheckboxListTile(
                      dense: true,
                      title: Text(e.value),
                      value: sel.contains(e.key),
                      onChanged: widget.locked
                          ? null
                          : (v) => setState(
                              () => v == true
                                  ? sel.add(e.key)
                                  : sel.remove(e.key),
                            ),
                    ),
                ],
              ),
            ),
            Row(
              children: [
                if (!widget.locked)
                  FilledButton(style: Act.save.filled, 
                    onPressed: () async {
                      if (await guard(
                            context,
                            () => widget.onSave(sel),
                            ok: 'تم حفظ الصلاحيات',
                          ) &&
                          context.mounted)
                        Navigator.pop(context);
                    },
                    child: const Text('حفظ'),
                  ),
                gap(),
                OutlinedButton(style: Act.close.quiet, 
                  onPressed: () => Navigator.pop(context),
                  child: const Text('إغلاق'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class BackupTab extends ConsumerStatefulWidget {
  const BackupTab({super.key});
  @override
  ConsumerState<BackupTab> createState() => _BS();
}

class _BS extends ConsumerState<BackupTab> {
  final dir = TextEditingController(), keep = TextEditingController();
  bool daily = true, onExit = true, loaded = false, busy = false;
  List<File> files = [];
  String last = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final a = ref.read(servicesProvider).accounting;
    dir.text = await a.setting('backup_dir');
    keep.text = await a.setting('backup_keep', '14');
    daily = await a.setting('backup_daily', '1') == '1';
    onExit = await a.setting('backup_on_exit', '1') == '1';
    last = await a.setting('last_backup_at');
    files = await ref.read(servicesProvider).backup.list();
    if (mounted) setState(() => loaded = true);
  }

  Future<void> _saveSettings() async {
    final a = ref.read(servicesProvider).accounting;
    await guard(context, () async {
      ref.read(servicesProvider).session.need('backup:edit');
      await a.setSetting('backup_dir', dir.text.trim());
      await a.setSetting(
        'backup_keep',
        '${int.tryParse(keep.text.replaceAll(',', '')) ?? 14}',
      );
      await a.setSetting('backup_daily', daily ? '1' : '0');
      await a.setSetting('backup_on_exit', onExit ? '1' : '0');
    }, ok: 'تم حفظ إعدادات النسخ');
    await _load();
  }

  Future<void> _now() async {
    setState(() => busy = true);
    await guard(context, () async {
      ref.read(servicesProvider).session.need('backup:add');
      final p = await ref.read(servicesProvider).backup.backupNow();
      if (mounted) toast(context, 'تم إنشاء النسخة والتحقق منها: $p');
    });
    await _load();
    if (mounted) setState(() => busy = false);
  }

  Future<void> _restore(String path) async {
    final sv = ref.read(servicesProvider);
    if (!await confirm(
      context,
      'ستُستعاد البيانات من:\n$path\n\nسيتم أخذ نسخة احتياطية من الوضع الحالي أولاً ثم إعادة تشغيل البرنامج. متابعة؟',
      yes: 'استعادة',
    ))
      return;
    if (!mounted) return;
    var ok = false;
    const wait = 'جارٍ استعادة البيانات… لا تغلق البرنامج.';
    await guard(context, () async {
      sv.session.need('backup:edit');
      await blocking(context, wait, () => sv.backup.prepareRestore(path));
      ok = true;
    });
    if (!ok || !mounted) return;
    final dbFile = sv.db.file!;
    try {
      await blocking(context, wait, () async {
        // an extra window holds the database open, and Windows cannot
        // replace a file in use
        await closeExtraWindows();
        await BackupService.restoreFile(dbFile, path, sv.db.close);
      });
    } catch (e) {
      if (mounted)
        toast(context, e is AppException ? e.message : '$e', error: true);
      // the live connection may be closed: restart so the app reopens the (original) file
    }
    await Process.start(
      Platform.resolvedExecutable,
      const [],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'إعدادات النسخ الاحتياطي',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: C.primary,
                      ),
                    ),
                    gap(),
                    TF(
                      dir,
                      'مجلد النسخ (فارغ = الافتراضي)',
                      suffix: IconButton(
                        icon: const Icon(Icons.folder_open),
                        onPressed: () async {
                          final d = await FilePicker.getDirectoryPath();
                          if (d != null) setState(() => dir.text = d);
                        },
                      ),
                    ),
                    gap(),
                    TF(keep, 'عدد النسخ المحفوظة', num: true),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('نسخة تلقائية يومية'),
                      value: daily,
                      onChanged: (v) => setState(() => daily = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('نسخة عند الإغلاق (عند وجود تغييرات)'),
                      value: onExit,
                      onChanged: (v) => setState(() => onExit = v),
                    ),
                    BusyButton(
                      onPressed: _saveSettings,
                      label: 'حفظ الإعدادات',
                    ),
                    gap(),
                    BusyButton(
                      kind: BusyKind.outlined,
                      busy: busy,
                      onPressed: busy ? null : _now,
                      icon: Icons.backup,
                      label: 'نسخة احتياطية الآن',
                    ),
                    gap(),
                    Text(
                      'آخر نسخة: ${last.isEmpty ? 'لا يوجد' : last.replaceFirst('T', ' ').substring(0, 16)}',
                      style: const TextStyle(color: C.muted),
                    ),
                    const Text(
                      'تُنشأ النسخ بآلية SQLite الآمنة (متوافقة مع WAL) وتُفحص سلامتها تلقائياً. اختر قرصاً خارجياً/USB كمجلد للنسخ لحماية أفضل.',
                      style: TextStyle(color: C.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        gap(12),
        Expanded(
          child: DataGrid(
            copyModule: 'backup',
            cols: [
              Col(
                'ملف النسخة',
                'name',
                flex: 3,
                fmt: (r) => (r['f'] as File).uri.pathSegments.last,
              ),
              Col(
                'الحجم',
                'size',
                fmt: (r) =>
                    '${((r['f'] as File).lengthSync() / 1024).round()} KB',
              ),
            ],
            rows: [
              for (final f in files) {'f': f, 'name': f.path, 'size': 0},
            ],
            empty: 'لا توجد نسخ',
            menu: [
              MenuAct(
                'استعادة هذه النسخة',
                (r) => _restore((r['f'] as File).path),
                icon: Icons.restore,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
