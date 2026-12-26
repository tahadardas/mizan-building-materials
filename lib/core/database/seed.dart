import '../permissions/permissions.dart';
import 'app_database.dart';

/// Foundation (reference) data only. No financial/test data.
Future<void> seedFoundation(AppDatabase db) async {
  const accounts = [
    ['1010', 'الصناديق', 'asset'],
    ['1100', 'المخزون', 'asset'],
    ['1200', 'ذمم الزبائن', 'asset'],
    ['1300', 'سلف العمال', 'asset'],
    ['1310', 'عهد الموظفين', 'asset'],
    ['2100', 'ذمم الموردين', 'liability'],
    ['2150', 'مواد مستلمة غير مفوترة (GRNI)', 'liability'],
    ['2200', 'مستحقات الأجور', 'liability'],
    ['3100', 'رأس المال', 'equity'],
    ['3200', 'المسحوبات', 'equity'],
    ['3900', 'أرصدة افتتاحية', 'equity'],
    ['4100', 'المبيعات', 'revenue'],
    ['4200', 'إيرادات النقل', 'revenue'],
    ['4300', 'إيرادات تأجير الآليات', 'revenue'],
    ['4900', 'تحميل تكاليف نقل داخلي', 'revenue'],
    ['5100', 'تكلفة البضاعة المباعة', 'expense'],
    ['5200', 'مصاريف العمال', 'expense'],
    ['5300', 'مصاريف الآليات', 'expense'],
    ['5390', 'أجرة نقل داخلي محمّلة على المخزون', 'expense'],
    ['5400', 'المصاريف العامة', 'expense'],
    ['5500', 'فروقات العملات', 'expense'],
    ['5600', 'أرباح وخسائر الجرد', 'expense'],
    ['5700', 'فروقات الصندوق', 'expense'],
  ];
  for (final a in accounts) {
    await db.ins('INSERT INTO accounts(code,name,type) VALUES(?,?,?)', a);
  }
  await db.ins(
    "INSERT INTO currencies(code,name,symbol,decimals,is_base) VALUES('USD','الدولار الأمريكي','\$',2,1)",
  );
  await db.ins(
    "INSERT INTO currencies(code,name,symbol,decimals,is_base) VALUES('SYP','الليرة السورية','ل.س',0,0)",
  );
  for (final r in Perm.defaultRoles.entries) {
    final id = await db.ins('INSERT INTO roles(name,is_system) VALUES(?,1)', [
      r.key,
    ]);
    for (final p in r.value) {
      await db.ins(
        'INSERT INTO role_permissions(role_id,permission) VALUES(?,?)',
        [id, p],
      );
    }
  }
  for (final u in [
    ['متر مكعب', 'م³'],
    ['كيس', 'كيس'],
    ['طن', 'طن'],
    ['كغ', 'كغ'],
    ['قطعة', 'قطعة'],
  ]) {
    await db.ins('INSERT INTO units(name,symbol) VALUES(?,?)', u);
  }
  final qc = await db.ins(
    "INSERT INTO product_categories(name) VALUES('مواد المقالع')",
  );
  final cc = await db.ins(
    "INSERT INTO product_categories(name) VALUES('الإسمنت')",
  );
  final m3 =
      (await db.q1("SELECT id FROM units WHERE name='متر مكعب'"))!['id'] as int;
  final bag =
      (await db.q1("SELECT id FROM units WHERE name='كيس'"))!['id'] as int;
  final ton =
      (await db.q1("SELECT id FROM units WHERE name='طن'"))!['id'] as int;
  // Example conversion factors (editable by the manager; historic docs keep their own snapshot).
  const quarry = {
    'الرمل': 25,
    'البحص': 20,
    'العدسية': 20,
    'السمسمية': 20,
    'رمل البلوك': 25,
    'رمل الطينة': 25,
  };
  var n = 1;
  for (final e in quarry.entries) {
    final pid = await db.ins(
      'INSERT INTO products(code,name,category_id,base_unit_id) VALUES(?,?,?,?)',
      ['P${n.toString().padLeft(3, '0')}', e.key, qc, m3],
    );
    n++;
    await db.ins(
      'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,1,1)',
      [pid, m3, 100000000],
    );
    await db.ins(
      'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,0,1)',
      [pid, bag, (100000000 / e.value).round()],
    );
  }
  final cem = await db.ins(
    'INSERT INTO products(code,name,category_id,base_unit_id) VALUES(?,?,?,?)',
    ['P${n.toString().padLeft(3, '0')}', 'الإسمنت', cc, bag],
  );
  await db.ins(
    'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,1,1)',
    [cem, bag, 100000000],
  );
  await db.ins(
    'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,1,0)',
    [cem, ton, 20 * 100000000],
  );

  // Base-unit factors are exact (1); extra-unit factors stay unconfirmed until
  // the manager approves them from the product card.
  await db.upd(
    'UPDATE product_units SET factor_confirmed=1 WHERE factor=100000000',
  );
  await db.ins(
    "INSERT INTO cashboxes(name,currency_code) VALUES('صندوق الدولار','USD')",
  );
  await db.ins(
    "INSERT INTO cashboxes(name,currency_code) VALUES('صندوق الليرة','SYP')",
  );
  for (final e in [
    ['مصاريف عامة', 'general'],
    ['كهرباء ومياه', 'general'],
    ['إيجار', 'general'],
    ['مصاريف عمال', 'labor'],
    ['مصاريف آليات', 'equipment'],
  ]) {
    await db.ins('INSERT INTO expense_types(name,category) VALUES(?,?)', e);
  }
  await db.ins("INSERT INTO service_items(name) VALUES('تأجير تركس')");
  for (final e in [
    ['E01', 'التركس', 'تركس'],
    ['E02', 'الجرار', 'جرار'],
    ['E03', 'التريلا', 'تريلا'],
  ]) {
    await db.ins('INSERT INTO equipment(code,name,type) VALUES(?,?,?)', e);
  }
  final defaults = {
    'first_run_done': '0',
    'center_name': 'مركز الرحمن لمواد البناء',
    'center_phone': '',
    'center_address': '',
    'base_currency': 'USD',
    'allow_negative_stock': '0',
    'closed_through': '',
    'backup_dir': '',
    'backup_keep': '14',
    'backup_on_exit': '1',
    'backup_daily': '1',
    'last_backup_at': '',
    'last_change_at': '',
    'fiscal_year_start_month': '1',
  };
  for (final e in defaults.entries) {
    await db.ins('INSERT INTO app_settings(skey,svalue) VALUES(?,?)', [
      e.key,
      e.value,
    ]);
  }
}
