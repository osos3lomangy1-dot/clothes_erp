import 'package:equatable/equatable.dart';

import '../../../../core/utils/money.dart';

class PurchaseCostAlertResult extends Equatable {
  final bool isLossRisk;
  final String message;

  const PurchaseCostAlertResult({
    required this.isLossRisk,
    required this.message,
  });

  @override
  List<Object?> get props => [isLossRisk, message];
}

class PurchaseCostAlert {
  const PurchaseCostAlert._();

  static PurchaseCostAlertResult? evaluate({
    required int previousCostPiasters,
    required int newCostPiasters,
    required int currentSellPiasters,
  }) {
    if (newCostPiasters <= 0) return null;
    if (previousCostPiasters == newCostPiasters &&
        (currentSellPiasters <= 0 || newCostPiasters < currentSellPiasters)) {
      return null;
    }

    if (currentSellPiasters > 0 && newCostPiasters >= currentSellPiasters) {
      return PurchaseCostAlertResult(
        isLossRisk: true,
        message:
            'تحذير: التكلفة الجديدة (${Money(newCostPiasters).toDisplay()} ج.م) تساوي أو تتجاوز سعر البيع الحالي (${Money(currentSellPiasters).toDisplay()} ج.م)',
      );
    }

    if (previousCostPiasters > 0 && previousCostPiasters != newCostPiasters) {
      return PurchaseCostAlertResult(
        isLossRisk: false,
        message:
            'تنبيه: سعر التكلفة تغيّر من ${Money(previousCostPiasters).toDisplay()} إلى ${Money(newCostPiasters).toDisplay()} ج.م (البيع الحالي: ${Money(currentSellPiasters).toDisplay()} ج.م)',
      );
    }

    return null;
  }
}

