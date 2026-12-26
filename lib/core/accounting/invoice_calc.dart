/// Screen-side invoice figures that must agree with posting.
library;

/// Stock direction of each document type.
int stockSign(String docType) =>
    docType == 'sale' || docType == 'purchase_return' ? -1 : 1;

/// Base-unit stock after saving: [current] already contains [original] (the
/// posted document being corrected, zero for a new one), which is taken out
/// before the new quantities are applied, so nothing is deducted twice.
int expectedStock({
  required String docType,
  required int current,
  required Iterable<int> lineQtyBase,
  int original = 0,
  int alreadyReceived = 0,
}) {
  final s = stockSign(docType);
  var added = lineQtyBase.fold(0, (a, b) => a + b);
  // quantities that entered stock with their trip are only billed, not added
  if (docType == 'purchase') {
    added -= alreadyReceived < added ? alreadyReceived : added;
  }
  return current - s * original + s * added;
}

/// The money of one document, computed the same way on screen and in posting.
class InvoiceTotals {
  InvoiceTotals.of({
    required String docType,
    required Iterable<int> lineTotals,
    this.discount = 0,
    String transportMode = 'none',
    int transport = 0,
    this.paid = 0,
    String freightMode = 'none',
    int freight = 0,
    int freightPaid = 0,
  }) : subtotal = lineTotals.fold(0, (a, b) => a + b),
       transport = docType == 'sale' && transportMode == 'separate'
           ? transport
           : 0,
       freightExternal = docType == 'purchase' && freightMode == 'external'
           ? freight
           : 0,
       freightPaid = docType == 'purchase' && freightMode == 'external'
           ? freightPaid
           : 0,
       freightInternal = docType == 'purchase' && freightMode == 'own'
           ? freight
           : 0;

  final int subtotal, discount, paid;

  /// Charged to the customer on top of the goods.
  final int transport;

  /// Inbound transport: the carrier is owed [freightExternal], never the
  /// supplier; own-equipment transport is an internal cost.
  final int freightExternal, freightPaid, freightInternal;

  /// What the party of the document owes or is owed.
  int get total => subtotal - discount + transport;
  int get remaining => total - paid;
  int get carrierRemaining => freightExternal - freightPaid;

  /// Cost of purchased material including its inbound transport.
  int get materialCost => total + freightExternal + freightInternal;
}
