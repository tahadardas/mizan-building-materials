import 'accounting_service.dart';

/// The center's rules, one place for their keys and defaults. A default is
/// always what the program did before the rule could be chosen.
class Policy {
  static const negativeStock = 'allow_negative_stock';
  static const strictLimits = 'strict_limits';
  static const creditSales = 'allow_credit_sales';
  static const belowCost = 'allow_below_cost';
  static const futureDates = 'allow_future_dates';
  static const maxDiscount = 'max_discount_percent';
  static const creditLimit = 'enforce_credit_limit';
  static const deliverAll = 'deliver_every_sale';
  static const wageCap = 'wage_within_due';
  static const closedDay = 'allow_closed_day';
  static const deletePosted = 'allow_delete_posted';

  static const defaults = {
    negativeStock: '0',
    strictLimits: '0',
    creditSales: '1',
    belowCost: '1',
    futureDates: '1',
    maxDiscount: '100',
    // a ceiling is only there once someone writes one on a card
    creditLimit: '1',
    deliverAll: '0',
    // a worker may be handed more than he has earned
    wageCap: '0',
    // money does not move on a day whose box was counted and closed
    closedDay: '0',
    // 1.4.7: a posted document is cancelled and kept, never erased
    deletePosted: '0',
  };
}

extension Policies on AccountingService {
  Future<String> policy(String key) => setting(key, Policy.defaults[key]!);
  Future<bool> allows(String key) async => await policy(key) == '1';
}
