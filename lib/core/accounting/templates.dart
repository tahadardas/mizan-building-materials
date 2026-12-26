import 'dart:convert';

import 'accounting_service.dart';

/// Ready-made documents: the fields that repeat, under a name. They only fill
/// the form; nothing is posted until the user saves, and they never change how
/// a document is booked. Kept in the settings, so a backup carries them.
class Templates {
  Templates.vouchers(this.acc) : _key = 'voucher_templates';
  Templates.invoices(this.acc) : _key = 'invoice_templates';
  final AccountingService acc;
  final String _key;

  Future<List<Map<String, Object?>>> list() async {
    final raw = await acc.setting(_key, '[]');
    try {
      return [
        for (final t in jsonDecode(raw) as List)
          Map<String, Object?>.from(t as Map),
      ];
    } on FormatException {
      return [];
    }
  }

  /// A template with the same name is replaced. [replacing] is the old name of
  /// one being edited, so renaming keeps its place.
  Future<void> save(
    String name,
    Map<String, Object?> fields, {
    String? replacing,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw AppException('اكتب اسم النمط');
    final all = await list();
    final at = all.indexWhere((t) => t['name'] == (replacing ?? n));
    if (replacing != null && replacing != n && all.any((t) => t['name'] == n)) {
      throw AppException('يوجد نمط آخر بهذا الاسم');
    }
    final value = {...fields, 'name': n};
    at < 0 ? all.add(value) : all[at] = value;
    await _write(all);
  }

  Future<void> remove(String name) async => _write([
    for (final t in await list())
      if (t['name'] != name) t,
  ]);

  Future<void> _write(List<Map<String, Object?>> all) =>
      acc.setSetting(_key, jsonEncode(all));
}
