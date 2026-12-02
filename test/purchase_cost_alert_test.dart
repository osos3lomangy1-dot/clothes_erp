import 'package:clothes_erp/features/purchases/domain/services/purchase_cost_alert.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PurchaseCostAlert.evaluate', () {
    test('returns null when cost <= 0 or unchanged and below sell price', () {
      expect(
        PurchaseCostAlert.evaluate(
          previousCostPiasters: 10000,
          newCostPiasters: 0,
          currentSellPiasters: 15000,
        ),
        isNull,
      );
      expect(
        PurchaseCostAlert.evaluate(
          previousCostPiasters: 10000,
          newCostPiasters: 10000,
          currentSellPiasters: 15000,
        ),
        isNull,
      );
    });

    test('returns warning (isLossRisk: false) when cost increases or decreases below sell price', () {
      final higher = PurchaseCostAlert.evaluate(
        previousCostPiasters: 10000,
        newCostPiasters: 12000,
        currentSellPiasters: 15000,
      );
      expect(higher, isNotNull);
      expect(higher!.isLossRisk, isFalse);
      expect(higher.message, contains('100.00'));
      expect(higher.message, contains('120.00'));
      expect(higher.message, contains('150.00'));

      final lower = PurchaseCostAlert.evaluate(
        previousCostPiasters: 10000,
        newCostPiasters: 8000,
        currentSellPiasters: 15000,
      );
      expect(lower, isNotNull);
      expect(lower!.isLossRisk, isFalse);
      expect(lower.message, contains('100.00'));
      expect(lower.message, contains('80.00'));
    });

    test('returns loss-risk warning (isLossRisk: true) when new cost >= sell price', () {
      final equalSell = PurchaseCostAlert.evaluate(
        previousCostPiasters: 10000,
        newCostPiasters: 15000,
        currentSellPiasters: 15000,
      );
      expect(equalSell, isNotNull);
      expect(equalSell!.isLossRisk, isTrue);
      expect(equalSell.message, contains('150.00'));

      final aboveSell = PurchaseCostAlert.evaluate(
        previousCostPiasters: 10000,
        newCostPiasters: 18000,
        currentSellPiasters: 15000,
      );
      expect(aboveSell, isNotNull);
      expect(aboveSell!.isLossRisk, isTrue);
      expect(aboveSell.message, contains('180.00'));
      expect(aboveSell.message, contains('150.00'));
    });
  });
}

