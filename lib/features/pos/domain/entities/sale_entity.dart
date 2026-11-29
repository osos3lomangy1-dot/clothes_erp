import 'package:equatable/equatable.dart';
import '../../../promotions/domain/entities/promotion.dart';
import 'payment_split.dart';
import 'sale_item_entity.dart';

class SaleEntity extends Equatable {
  final String id;
  final String? shortRef;
  final DateTime date;
  final String cashierId;
  final String cashierName;
  final List<SaleItemEntity> items;
  final int subtotal;
  final int discount;
  final int total;
  final String paymentMethod;
  final String? customerId;
  final String? customerName;
  final String? customerPhone;
  final String syncStatus;
  final List<PaymentSplit>? splits;
  final PromotionEvaluationResult? promotionResult;
  final int promotionDiscount;
  final String? operationId;
  final String? cartHash;

  const SaleEntity({
    required this.id,
    this.shortRef,
    required this.date,
    required this.cashierId,
    this.cashierName = '',
    required this.items,
    this.subtotal = 0,
    this.discount = 0,
    this.total = 0,
    required this.paymentMethod,
    this.customerId,
    this.customerName,
    this.customerPhone,
    this.syncStatus = 'synced',
    this.splits,
    this.promotionResult,
    this.promotionDiscount = 0,
    this.operationId,
    this.cartHash,
  });

  @override
  List<Object?> get props => [
        id,
        shortRef,
        date,
        cashierId,
        cashierName,
        items,
        subtotal,
        discount,
        total,
        paymentMethod,
        customerId,
        customerName,
        customerPhone,
        syncStatus,
        splits,
        promotionResult,
        promotionDiscount,
      ];
}
