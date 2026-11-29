/// Guards quantity inputs against accidental barcode scans (>= 100,000).
class QuantityGuard {
  const QuantityGuard._();

  static const int maxAllowedQuantity = 99999;

  static const String barcodeInQuantityMessage =
      'الكمية المدخلة كبيرة جداً — تأكد من عدم مسح الباركود داخل خانة الكمية';

  static bool isLikelyBarcodeQuantity(int qty) => qty > maxAllowedQuantity;
}

