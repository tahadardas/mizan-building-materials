/// Permission catalogue + enforcement. Enforced inside services (not only UI).
class Perm {
  static const modules = <String, String>{
    'products': 'المواد',
    'inventory': 'المخزون والجرد',
    'sales': 'المبيعات',
    'purchases': 'المشتريات',
    'contacts': 'الزبائن والموردون',
    'treasury': 'الصندوق',
    'employees': 'العمال',
    'payroll': 'الدوام والأجور',
    'equipment': 'الآليات والنقلات',
    'reports': 'التقارير',
    'settings': 'الإعدادات',
    'users': 'المستخدمون',
    'backup': 'النسخ الاحتياطي',
  };
  static const actions = <String, String>{
    'view': 'عرض',
    'add': 'إضافة',
    'edit': 'تعديل',
    'cancel': 'إلغاء',
    'print': 'طباعة',
    'export': 'تصدير',
  };
  static const extras = <String, String>{
    'cost.view': 'الاطلاع على التكلفة',
    'profit.view': 'الاطلاع على الأرباح',
    'stock.negative': 'تغيير إعداد البيع بالسالب',
    'period.close': 'إغلاق الفترات المالية',
    'reports.financial': 'التقارير المالية',
    'units.approve': 'اعتماد معاملات تحويل الوحدات',
    'stock.sell_negative': 'البيع والإخراج بالسالب',
    'attendance.manage': 'تسجيل الدوام',
    'payroll.post': 'ترحيل الأجور',
    'payroll.cancel': 'إلغاء كشف الأجور',
    'equipment.hours': 'تسجيل ساعات تشغيل الآليات',
    'equipment.trips': 'تسجيل النقلات',
    'equipment.expenses': 'تسجيل مصاريف الآليات',
    'equipment.rentals': 'فواتير تأجير الآليات',
    'treasury.receipt': 'الصندوق: سند قبض',
    'treasury.payment': 'الصندوق: سند دفع لمورد',
    'treasury.expense': 'الصندوق: سند مصروف',
    'treasury.advance': 'الصندوق: سلفة عامل',
    'treasury.wage': 'الصندوق: دفع أجور',
    'treasury.transfer': 'الصندوق: تحويل بين الصناديق',
    'treasury.exchange': 'الصندوق: صرافة',
    'treasury.adjustment': 'الصندوق: تسوية',
    'treasury.close': 'الصندوق: إغلاق اليومية',
    'treasury.capital': 'الصندوق: رأس مال',
    'treasury.drawing': 'الصندوق: مسحوبات',
    'custody.issue': 'العهد: صرف عهدة',
    'custody.settle': 'العهد: تصفية وإرجاع وتعويض',
  };

  /// New granular treasury/custody permissions (v1.1).
  static const treasuryGranular = <String>[
    'treasury.receipt',
    'treasury.payment',
    'treasury.expense',
    'treasury.advance',
    'treasury.wage',
    'treasury.transfer',
    'treasury.exchange',
    'treasury.adjustment',
    'treasury.close',
    'treasury.capital',
    'treasury.drawing',
    'custody.issue',
    'custody.settle',
  ];

  static List<String> all() => [
    for (final m in modules.keys)
      for (final a in actions.keys) '$m:$a',
    ...extras.keys,
  ];

  static String label(String perm) {
    if (extras.containsKey(perm)) return extras[perm]!;
    final s = perm.split(':');
    return '${modules[s[0]] ?? s[0]} - ${actions[s[1]] ?? s[1]}';
  }

  static List<String> _mods(List<String> mods, List<String> acts) => [
    for (final m in mods)
      for (final a in acts) '$m:$a',
  ];

  static final defaultRoles = <String, List<String>>{
    'المدير': all(),
    'المحاسب': [
      ..._mods(
        [
          'products',
          'inventory',
          'sales',
          'purchases',
          'contacts',
          'treasury',
          'reports',
        ],
        ['view', 'add', 'edit', 'cancel', 'print', 'export'],
      ),
      'cost.view',
      'profit.view',
      'reports.financial',
      ...treasuryGranular.where(
        (p) => !['treasury.capital', 'treasury.drawing'].contains(p),
      ),
      'employees:view',
      'payroll:view',
      'equipment:view',
      'attendance.manage',
      'payroll.post',
      'payroll.cancel',
      'equipment.expenses',
      'equipment.rentals',
      'equipment.hours',
      'equipment.trips',
    ],
    'البائع': [
      'products:view',
      'inventory:view',
      'contacts:view',
      'contacts:add',
      'sales:view',
      'sales:add',
      'sales:print',
      'treasury:view',
      'treasury.receipt',
    ],
    // The supervisor records attendance, trips and machine hours only: no
    // payroll posting, no money, no financial rental documents.
    'المشرف': [
      ..._mods(['payroll', 'equipment', 'employees'], ['view', 'print']),
      'attendance.manage',
      'equipment.hours',
      'equipment.trips',
      'products:view',
    ],
  };
}

class PermissionDenied implements Exception {
  PermissionDenied(this.perm);
  final String perm;
  @override
  String toString() => 'ليس لديك صلاحية: ${Perm.label(perm)}';
}

/// The current signed-in user and their permissions.
class Session {
  Session({
    required this.userId,
    required this.username,
    required this.fullName,
    required this.roleId,
    required Set<String> permissions,
    this.readOnly = false,
  }) : _perms = Set.unmodifiable(permissions);

  /// A second window: whatever the role holds, only looking, printing and
  /// exporting. The stored grant is kept whole so it can be re-validated.
  final bool readOnly;
  static bool _looks(String p) =>
      p.endsWith(':view') ||
      p.endsWith(':print') ||
      p.endsWith(':export') ||
      const {'cost.view', 'profit.view', 'reports.financial'}.contains(p);
  final int userId;
  final String username;
  final String fullName;
  final int roleId;
  final Set<String> _perms;

  Set<String> get permissions => _perms;
  bool can(String perm) =>
      _perms.contains(perm) && (!readOnly || _looks(perm));
  void require(String perm) {
    if (!can(perm)) throw PermissionDenied(perm);
  }

  bool get canSeeCost => can('cost.view');
  bool get canSeeProfit => can('profit.view');
}

/// Fail-closed permission check: a missing session is always denied.
extension SessionGuard on Session? {
  void need(String perm) {
    final s = this;
    if (s == null) throw PermissionDenied(perm);
    s.require(perm);
  }

  bool allows(String perm) => this?.can(perm) ?? false;
}
