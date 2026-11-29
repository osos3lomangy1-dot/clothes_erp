import '../../domain/entities/sale_item_entity.dart';

class PosDiscountGuardResult {
  final bool exceedsMaxDiscount;
  final double actualDiscountPercent;
  final bool hasBelowCostSale;
  final String? belowCostItemName;
  final double? belowCostEffectiveUnitPrice;
  final int? belowCostUnitCost;

  const PosDiscountGuardResult({
    this.exceedsMaxDiscount = false,
    this.actualDiscountPercent = 0.0,
    this.hasBelowCostSale = false,
    this.belowCostItemName,
    this.belowCostEffectiveUnitPrice,
    this.belowCostUnitCost,
  });

  bool get requiresManagerApproval => exceedsMaxDiscount || hasBelowCostSale;
}

/// Evaluates cashier max-discount and prevent-below-cost rules using
/// pro-rata distribution of invoice-level discounts across line items.
class PosDiscountGuard {
  const PosDiscountGuard._();

  static PosDiscountGuardResult evaluate({
    required List<SaleItemEntity> cart,
    required int Function(String variantId) costLookup,
    required int subtotalPiasters,
    required int totalPiasters,
    required double maxDiscountPercent,
    required bool preventBelowCostSale,
  }) {
    final saleItems = cart.where((i) => !i.isReturn).toList();
    if (saleItems.isEmpty) {
      return const PosDiscountGuardResult();
    }

    int grossSubtotal = 0;
    for (final item in saleItems) {
      grossSubtotal += (item.price * item.effectiveQuantity).round();
    }

    final effectiveBase = grossSubtotal > 0 ? grossSubtotal : subtotalPiasters;
    final totalDiscountFromGross =
        (effectiveBase - totalPiasters).clamp(0, effectiveBase);
    final actualDiscountPercent = effectiveBase > 0
        ? (totalDiscountFromGross / effectiveBase) * 100.0
        : 0.0;

    final exceedsMaxDiscount = maxDiscountPercent < 100.0 &&
        actualDiscountPercent > maxDiscountPercent + 0.01;

    bool hasBelowCostSale = false;
    String? belowCostItemName;
    double? belowCostEffectiveUnitPrice;
    int? belowCostUnitCost;

    if (preventBelowCostSale) {
      final invoiceLevelDiscount =
          (subtotalPiasters - totalPiasters).clamp(0, subtotalPiasters);

      for (final item in saleItems) {
        final cost = costLookup(item.variantId);
        if (cost <= 0) continue;

        final qty = item.effectiveQuantity;
        if (qty <= 0) continue;

        final lineSubtotal = (item.price * qty - item.discount - item.promotionDiscount)
            .clamp(0.0, double.infinity);
        final proRataShare = subtotalPiasters > 0
            ? (lineSubtotal / subtotalPiasters) * invoiceLevelDiscount
            : 0.0;
        final netLineTotal = lineSubtotal - proRataShare;
        final netUnitPrice = netLineTotal / qty;

        if (netUnitPrice < cost - 0.01) {
          hasBelowCostSale = true;
          belowCostItemName = item.productName;
          belowCostEffectiveUnitPrice = netUnitPrice;
          belowCostUnitCost = cost;
          break;
        }
      }
    }

    return PosDiscountGuardResult(
      exceedsMaxDiscount: exceedsMaxDiscount,
      actualDiscountPercent: actualDiscountPercent,
      hasBelowCostSale: hasBelowCostSale,
      belowCostItemName: belowCostItemName,
      belowCostEffectiveUnitPrice: belowCostEffectiveUnitPrice,
      belowCostUnitCost: belowCostUnitCost,
    );
  }
}
