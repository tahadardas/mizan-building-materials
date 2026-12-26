import '../features/verification/verification_screen.dart';
import '../core/accounting/templates.dart';
import '../core/widgets/commands.dart';
import '../core/widgets/common.dart';
import '../core/widgets/unsaved.dart';
import '../core/widgets/windows.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../features/dashboard/dashboard_screen.dart';
import '../features/employees/workers_screen.dart';
import '../features/equipment/equipment_screen.dart';
import '../features/contacts/accounts_screen.dart';
import '../features/products/products_screen.dart';
import '../features/purchases/invoices_screen.dart';
import '../features/reports/reports_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/treasury/treasury_screen.dart';
import '../features/treasury/voucher_dialog.dart';
import '../features/sales/invoice_dialog.dart';
import '../features/employees/attendance_dialogs.dart';
import '../features/equipment/equipment_dialogs.dart';
import 'view_prefs.dart';
import 'providers.dart';
import 'secondary_window.dart';
import '../features/accounting/accounting_screen.dart';
import 'theme.dart';

/// Whether the side menu is folded to icons.
class Sidebar extends Notifier<bool> {
  @override
  bool build() => false;
  void toggle() => state = !state;
}

final sidebarProvider = NotifierProvider<Sidebar, bool>(Sidebar.new);

/// A whole screen in its own window, to read beside what is being entered.
void openScreenWindow(BuildContext context, String title, Widget screen) =>
    Windows.i.open<void>(
      context,
      title: title,
      size: const Size(1000, 700),
      builder: (_) => Scaffold(
        body: Padding(padding: const EdgeInsets.all(12), child: screen),
      ),
    );

/// The saved invoice patterns, read again whenever something changed.
final _patternsProvider = FutureProvider.autoDispose((ref) {
  ref.watch(tickProvider);
  return Templates.invoices(ref.watch(servicesProvider).accounting).list();
});

class Shell extends ConsumerWidget {
  const Shell({super.key});

  static const items = <(String, IconData, String?)>[
    ('الرئيسية', Icons.dashboard_outlined, null),
    ('المواد', Icons.inventory_2_outlined, 'products:view'),
    ('المبيعات', Icons.point_of_sale, 'sales:view'),
    ('المشتريات', Icons.shopping_cart_outlined, 'purchases:view'),
    ('الزبائن والموردون', Icons.groups_outlined, 'contacts:view'),
    ('الصندوق', Icons.account_balance_wallet_outlined, 'treasury:view'),
    ('الحسابات', Icons.account_tree_outlined, 'reports.financial'),
    ('العمال', Icons.engineering_outlined, 'employees:view'),
    ('الآليات', Icons.local_shipping_outlined, 'equipment:view'),
    ('التقارير', Icons.assessment_outlined, 'reports:view'),
    ('الإعدادات', Icons.settings_outlined, null),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider)!;
    final nav = ref.watch(navProvider);
    final folded = ref.watch(sidebarProvider);
    final patterns = ref.watch(_patternsProvider).value ?? const [];
    final sectionKeys = <int, Cmd>{
      Sec.sales: Cmd.sales,
      Sec.purchases: Cmd.purchases,
      Sec.products: Cmd.products,
      Sec.accounts: Cmd.accounts,
      Sec.workers: Cmd.workers,
      Sec.equipment: Cmd.equipment,
      Sec.treasury: Cmd.treasury,
    };
    // a shortcut reaches no further than the sidebar does
    void go(int sec, [int tab = -1]) {
      final need = items[sec].$3;
      if (need == null || s.can(need)) {
        ref.read(navProvider.notifier).go(sec, tab);
      }
    }

    void sale() => showInvoiceDialog(context, 'sale');
    void purchase() => showInvoiceDialog(context, 'purchase');
    void receipt() {
      if (s.can('treasury.receipt')) showVoucherDialog(context, 'receipt');
    }

    void payment() {
      if (s.can('treasury.payment')) showVoucherDialog(context, 'payment');
    }

    final screens = <Widget>[
      const DashboardScreen(),
      const ProductsScreen(),
      const InvoicesScreen(docType: 'sale'),
      const InvoicesScreen(docType: 'purchase'),
      const AccountsScreen(),
      const TreasuryScreen(),
      const AccountingScreen(),
      const WorkersScreen(),
      const EquipmentScreen(),
      const ReportsScreen(),
      const SettingsScreen(),
    ];

    final quick = <(String, IconData, VoidCallback)>[
      if (s.can('sales:add')) ('بيع جديد', Icons.point_of_sale, sale),
      if (s.can('purchases:add'))
        ('شراء جديد', Icons.shopping_cart_checkout, purchase),
      if (s.can('treasury.receipt'))
        ('${Cmd.receipt.hint}', Icons.south_west, receipt),
      if (s.can('treasury.payment'))
        ('${Cmd.payment.hint}', Icons.north_east, payment),
      if (s.can('attendance.manage'))
        (
          'دوام',
          Icons.fact_check_outlined,
          () => showAttendanceDialog(context),
        ),
      if (s.can('equipment.trips'))
        ('نقلة', Icons.local_shipping, () => showTripDialog(context)),
      if (s.can('equipment.rentals'))
        ('تأجير تركس', Icons.construction, () => showRentalDialog(context)),
    ];

    final keys = <ShortcutActivator, VoidCallback>{
      once(LogicalKeyboardKey.f1): () => go(Sec.sales),
      once(LogicalKeyboardKey.f2): () => go(Sec.purchases),
      once(LogicalKeyboardKey.f3): receipt,
      once(LogicalKeyboardKey.f4): payment,
      once(LogicalKeyboardKey.f5): () => go(Sec.products, 3),
      once(LogicalKeyboardKey.f6): () => go(Sec.accounts, 1),
      once(LogicalKeyboardKey.f7): () => go(Sec.workers, 1),
      once(LogicalKeyboardKey.f8): () => go(Sec.equipment, 1),
      once(LogicalKeyboardKey.f9): () => go(Sec.treasury),
      if (s.can('sales:view') || s.can('contacts:view'))
        once(LogicalKeyboardKey.f10): () => showVerification(context),
    };
    // the same keys work while the keyboard is inside a window
    Windows.i.shortcuts = keys;

    return CallbackShortcuts(
      bindings: keys,
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Column(
            children: [
              Container(
                height: 52,
                color: C.primary,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    const Icon(Icons.balance, color: Colors.white),
                    const SizedBox(width: 8),
                    const Text(
                      'ميزان',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 16),
                    IconButton(
                      tooltip: folded ? 'إظهار القائمة' : 'طي القائمة',
                      onPressed: () =>
                          ref.read(sidebarProvider.notifier).toggle(),
                      icon: const Icon(Icons.menu, color: Colors.white),
                    ),
                    Text(
                      items[nav.section].$1,
                      style: const TextStyle(
                        color: C.secondary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 16),
                    // narrow screens (Windows scaling 125/150%): scroll
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final q in quick)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                child: TextButton.icon(
                                  onPressed: q.$3,
                                  icon: Icon(
                                    q.$2,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  label: Text(
                                    q.$1,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                    ),
                                  ),
                                  style: TextButton.styleFrom(
                                    backgroundColor: Colors.white12,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      s.fullName,
                      style: const TextStyle(color: Colors.white70),
                    ),
                    // an icon menu: the row of quick buttons has no room left
                    if (s.can('reports:view') || s.can('contacts:view'))
                      PopupMenuButton<(String, Widget)>(
                        tooltip: 'كشف الحساب أو التقارير في نافذة',
                        icon: const Icon(
                          Icons.picture_in_picture_alt,
                          color: Colors.white,
                        ),
                        onSelected: (w) =>
                            openScreenWindow(context, w.$1, w.$2),
                        itemBuilder: (_) => [
                          if (s.can('contacts:view'))
                            const PopupMenuItem(
                              value: ('كشف الحساب', StatementView()),
                              child: Text('كشف حساب بنافذة'),
                            ),
                          if (s.can('reports:view'))
                            const PopupMenuItem(
                              value: ('التقارير', ReportsScreen()),
                              child: Text('التقارير بنافذة'),
                            ),
                        ],
                      ),
                    if (s.can('reports:view') || s.can('contacts:view'))
                      IconButton(
                        tooltip:
                            'نافذة إضافية لكشف الحساب والتقارير (للشاشة الثانية)',
                        onPressed: () =>
                            guard(context, () => openExtraWindow(s.userId)),
                        icon: const Icon(
                          Icons.open_in_new,
                          color: Colors.white,
                        ),
                      ),
                    if (s.can('sales:view') || s.can('contacts:view'))
                      IconButton(
                        tooltip: 'التحقق من المستندات (F10)',
                        onPressed: () => showVerification(context),
                        icon: const Icon(
                          Icons.verified_user_outlined,
                          color: Colors.white,
                        ),
                      ),
                    IconButton(
                      tooltip: 'تسجيل الخروج',
                      onPressed: () async {
                        // open windows close with the session: ask first
                        if (await AppExit.askAll() && context.mounted) {
                          ref.read(sessionProvider.notifier).set(null);
                        }
                      },
                      icon: const Icon(Icons.logout, color: Colors.white),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  // a short screen starts at the top, never floats centred
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: folded ? 56 : 180,
                      child: Material(
                        color: C.surface,
                        child: ListView(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          children: [
                            for (var i = 0; i < items.length; i++) ...[
                              if (items[i].$3 == null || s.can(items[i].$3!))
                                ListTile(
                                  dense: true,
                                  selected: nav.section == i,
                                  selectedTileColor: C.secondary.withValues(
                                    alpha: .12,
                                  ),
                                  selectedColor: C.primary,
                                  leading: folded
                                      ? null
                                      : Icon(items[i].$2, size: 20),
                                  trailing: folded || sectionKeys[i] == null
                                      ? null
                                      : Text(
                                          sectionKeys[i]!.keys,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: C.muted,
                                          ),
                                        ),
                                  title: folded
                                      ? Tooltip(
                                          message: items[i].$1,
                                          child: Icon(items[i].$2, size: 20),
                                        )
                                      : Text(
                                          items[i].$1,
                                          style: TextStyle(
                                            fontWeight: nav.section == i
                                                ? FontWeight.w800
                                                : FontWeight.w500,
                                          ),
                                        ),
                                  onTap: () => go(i),
                                ),
                              // each saved pattern starts its own invoice,
                              // under the section it belongs to
                              if (!folded &&
                                  (i == Sec.sales && s.can('sales:add') ||
                                      i == Sec.purchases &&
                                          s.can('purchases:add')))
                                for (final t in patterns)
                                  if (t['type'] ==
                                      (i == Sec.sales ? 'sale' : 'purchase'))
                                    ListTile(
                                      dense: true,
                                      visualDensity: VisualDensity.compact,
                                      contentPadding:
                                          const EdgeInsetsDirectional.only(
                                            start: 34,
                                            end: 8,
                                          ),
                                      leading: const Icon(
                                        Icons.subdirectory_arrow_left,
                                        size: 16,
                                      ),
                                      minLeadingWidth: 16,
                                      title: Text(
                                        '${t['name']}',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      onTap: () => showInvoiceDialog(
                                        context,
                                        i == Sec.sales ? 'sale' : 'purchase',
                                        pattern: '${t['name']}',
                                      ),
                                    ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: KeyedSubtree(
                          key: ValueKey(nav.section),
                          child: screens[nav.section],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const ZoomBar(),
            ],
          ),
        ),
      ),
    );
  }
}
