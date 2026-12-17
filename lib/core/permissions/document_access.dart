import '../database/app_database.dart';
import 'permissions.dart';

/// One place that decides who may load a document (B13). Hiding an Edit button
/// is not protection: every path that fetches document details — opening,
/// previous/next, jump-by-number, last document, statement and report drill
/// down, print, copy, export — goes through this policy BEFORE reading them.
class DocumentAccessPolicy {
  static const _invoiceTypes = {
    'sales': ['sale', 'sale_return'],
    'purchases': ['purchase', 'purchase_return'],
  };

  /// Invoice types the session may view.
  static List<String> invoiceTypes(Session? s) => [
    for (final e in _invoiceTypes.entries)
      if (s.allows('${e.key}:view')) ...e.value,
  ];

  /// Permission needed to view [kind] (for invoices pass [docType]).
  static String viewPermission(String kind, {String? docType}) =>
      switch (kind) {
        'invoice' =>
          (docType ?? '').startsWith('purchase')
              ? 'purchases:view'
              : 'sales:view',
        'voucher' => 'treasury:view',
        'payroll' => 'payroll:view',
        'custody' => 'employees:view',
        'rental' || 'trip' || 'equip_exp' => 'equipment:view',
        _ => 'admin',
      };

  /// SQL condition limiting a document table to what [s] may view
  /// (null = no restriction beyond the table itself, '0' = nothing).
  static String? navCondition(Session? s, String kind) {
    if (kind == 'invoice') {
      final t = invoiceTypes(s);
      if (t.isEmpty) return '0';
      return "doc_type IN (${t.map((e) => "'$e'").join(',')})";
    }
    return s.allows(viewPermission(kind)) ? null : '0';
  }

  /// Throws [PermissionDenied] unless the session may view document [id].
  static Future<void> ensureView(
    AppDatabase db,
    Session? s,
    String kind,
    int id,
  ) async {
    String? dt;
    if (kind == 'invoice') {
      dt =
          (await db.q1('SELECT doc_type FROM invoices WHERE id=?', [
                id,
              ]))?['doc_type']
              as String?;
      if (dt == null) return; // nothing to protect: caller reports not found
    }
    s.need(viewPermission(kind, docType: dt));
  }

  /// Printing/exporting reuses the view permission plus the module's own
  /// print/export right.
  static void ensurePrint(Session? s, String kind, {String? docType}) {
    ensureViewPerm(s, kind, docType: docType);
    final mod = viewPermission(kind, docType: docType).split(':').first;
    s.need('$mod:print');
  }

  static void ensureViewPerm(Session? s, String kind, {String? docType}) =>
      s.need(viewPermission(kind, docType: docType));

  /// Module of a document kind (for print/export rights).
  static String moduleOf(String kind, {String? docType}) =>
      viewPermission(kind, docType: docType).split(':').first;

  /// Export (PDF/Excel/copy) right of a module; modules without their own
  /// export right (payroll, equipment, employees) fall back to print.
  static String exportPermission(String module) =>
      const {'payroll', 'equipment', 'employees'}.contains(module)
      ? '$module:print'
      : '$module:export';

  static void ensureExport(Session? s, String kind, {String? docType}) {
    ensureViewPerm(s, kind, docType: docType);
    s.need(exportPermission(moduleOf(kind, docType: docType)));
  }

  static void ensureCopy(Session? s, String kind, {String? docType}) =>
      ensureExport(s, kind, docType: docType);

  static void ensureCostView(Session? s) => s.need('cost.view');

  static void ensureProfitView(Session? s) => s.need('profit.view');

  /// Single decision for an already built document: the view/cost/profit
  /// rights it was built under PLUS the right for the action
  /// (`print` | `export` | `copy`), checked against the live session at the
  /// moment of execution.
  static void ensureAction(
    Session? s,
    String action, {
    String? module,
    Set<String> needs = const {},
  }) {
    for (final n in needs) {
      s.need(n);
    }
    if (module == null) return;
    switch (action) {
      case 'print':
        s.need('$module:print');
      case 'export' || 'copy':
        s.need(exportPermission(module));
      default:
        throw ArgumentError(action);
    }
  }
}
