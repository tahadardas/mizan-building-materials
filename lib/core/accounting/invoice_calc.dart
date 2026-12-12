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
}) {
  final s = stockSign(docType);
  return current - s * original + s * lineQtyBase.fold(0, (a, b) => a + b);
}
