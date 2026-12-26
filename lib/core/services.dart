import 'printing/issue_service.dart';
import 'printing/template_store.dart';
import 'attachments.dart';
import 'accounting/audit_center.dart';
import 'accounting/cheques.dart';
import 'accounting/delivery.dart';
import 'accounting/depreciation.dart';
import 'accounting/settlement.dart';
import 'dart:io';
import 'accounting/accounting_service.dart';
import 'permissions/document_access.dart';
import 'printing/export_service.dart';
import 'widgets/grid.dart';
import 'accounting/custody_service.dart';
import 'accounting/equipment_service.dart';
import 'accounting/goods_receipt_service.dart';
import 'accounting/maintenance.dart';
import 'accounting/inventory_service.dart';
import 'accounting/integrity_service.dart';
import 'accounting/profit_service.dart';
import 'accounting/negative_stock_service.dart';
import 'accounting/payroll_service.dart';
import 'accounting/partner_service.dart';
import 'accounting/account_service.dart';
import 'accounting/product_service.dart';
import 'accounting/trading_service.dart';
import 'accounting/treasury_service.dart';
import 'backup/backup_service.dart';
import 'currency/currency_service.dart';
import 'database/app_database.dart';
import 'permissions/auth_service.dart';
import 'master_service.dart';
import 'permissions/permissions.dart';

/// Central wiring of all domain services around one database + current session.
class Services {
  Services(this.db, this.dataDir) {
    accounting = AccountingService(db, () => session);
    inventory = InventoryService(db, accounting);
    negative = NegativeStockService(db, accounting, inventory);
    goods = GoodsReceiptService(db, accounting, inventory, negative);
    inventory.receipts = goods;
    profit = ProfitService(db);
    integrity = IntegrityService(db, accounting, inventory);
    audit = AuditCenter(db, integrity, inventory);
    trading = TradingService(
      db,
      accounting,
      inventory,
      negative,
      goods,
      () => session,
    );
    treasury = TreasuryService(db, accounting, () => session);
    partners = PartnerService(db, accounting, () => session);
    accounts = AccountService(db, accounting, () => session);
    payroll = PayrollService(db, accounting, () => session);
    custody = CustodyService(
      db,
      accounting,
      inventory,
      negative,
      goods,
      () => session,
    );
    equipment = EquipmentService(
      db,
      accounting,
      inventory,
      goods,
      () => session,
    );
    currency = CurrencyService(db, accounting);
    products = ProductService(db, accounting, () => session);
    auth = AuthService(db);
    accounting.sessionValidator = auth.validate;
    // each user's columns and saved filters; a viewing window cannot write
    GridStore.session.clear();
    GridStore.load = (table) async => session == null
        ? ''
        : accounting.setting('grid:${session!.userId}:$table');
    GridStore.save = (table, value) async {
      if (session == null || session!.readOnly) return;
      await accounting.setSetting('grid:${session!.userId}:$table', value);
    };
    ExportService.sealer = (s) async =>
        session == null ? const {} : issues.seal(s);
    ExportService.printLog = (s) async {
      if (session != null) await issues.printed(s);
    };
    ExportService.templateFor = (d, chosen) async =>
        session == null ? null : templates.resolve(d, chosen);
    ExportService.loadSettings = (key) async =>
        session == null ? '' : accounting.setting(key);
    ExportService.saveSettings = (key, value) async {
      if (session == null || session!.readOnly) return;
      await accounting.setSetting(key, value);
    };
    DataGrid.copyAuthorizer = (module, needs) async {
      final s = session;
      if (s == null) throw AppException('سجّل الدخول أولاً');
      await auth.validate(s);
      DocumentAccessPolicy.ensureAction(
        s,
        'copy',
        module: module,
        needs: needs,
      );
    };
    ExportService.letterhead = () async => (
      name: await accounting.setting('center_name'),
      phone: await accounting.setting('center_phone'),
      address: await accounting.setting('center_address'),
    );
    ExportService.authorizer = (d, action) async {
      final s = session;
      if (s == null) throw AppException('سجّل الدخول أولاً');
      await auth.validate(s);
      DocumentAccessPolicy.ensureAction(
        s,
        action,
        module: d.module,
        needs: d.needs,
      );
    };
    master = MasterService(db, accounting, () => session);
    backup = BackupService(db, accounting, dataDir);
  }
  final AppDatabase db;
  final Directory dataDir;
  Session? session;
  late final AccountingService accounting;
  late final InventoryService inventory;
  late final NegativeStockService negative;
  late final GoodsReceiptService goods;
  late final IntegrityService integrity;
  late final AuditCenter audit;
  late final ProfitService profit;
  late final TradingService trading;
  late final PartnerService partners;
  late final settlement = SettlementService(db, accounting);
  late final maintenance = MaintenanceService(
    db,
    accounting,
    inventory,
    trading,
    integrity,
    backup,
  );
  late final delivery = DeliveryService(db, accounting);
  late final attachments = Attachments(db, accounting);
  late final templates = TemplateStore(db, accounting);
  late final issues = IssueService(db, accounting);
  late final cheques = ChequeService(db, accounting, treasury);
  late final depreciation = DepreciationService(db, accounting);
  late final AccountService accounts;
  late final TreasuryService treasury;
  late final PayrollService payroll;
  late final CustodyService custody;
  late final EquipmentService equipment;
  late final CurrencyService currency;
  late final AuthService auth;
  late final ProductService products;
  late final MasterService master;
  late final BackupService backup;
}
