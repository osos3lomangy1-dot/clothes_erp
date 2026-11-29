import 'dart:convert';

/// Configuration for Cashier permissions controlled by Manager/Admin
class CashierPermissionsConfig {
  /// Allow cashier to process credit sales (on-account / deferred payment)
  final bool allowCreditSale;

  /// Allow cashier to initiate and process installment sales
  final bool allowInstallments;

  /// Allow cashier to receive incoming goods shipments into inventory
  final bool allowGoodsIntake;

  /// Allow cashier to add and edit customer records
  final bool allowManageCustomers;

  /// Allow cashier to record minor petty cash expenses from drawer
  final bool allowCashExpenses;

  /// Allow cashier to view global invoice history beyond current shift
  final bool allowViewInvoicesHistory;

  /// Allow cashier to apply exceptional manual discounts on POS
  final bool allowManualDiscount;

  /// Allow cashier to view purchases and supplier invoices
  final bool allowViewPurchases;

  /// Maximum discount percentage allowed for cashier without manager approval (0..100)
  final double maxDiscountPercent;

  /// Prevent cashier from selling items below their cost price without manager approval
  final bool preventBelowCostSale;

  const CashierPermissionsConfig({
    this.allowCreditSale = false,
    this.allowInstallments = false,
    this.allowGoodsIntake = false,
    this.allowManageCustomers = true,
    this.allowCashExpenses = false,
    this.allowViewInvoicesHistory = false,
    this.allowManualDiscount = false,
    this.allowViewPurchases = false,
    this.maxDiscountPercent = 100.0,
    this.preventBelowCostSale = false,
  });

  CashierPermissionsConfig copyWith({
    bool? allowCreditSale,
    bool? allowInstallments,
    bool? allowGoodsIntake,
    bool? allowManageCustomers,
    bool? allowCashExpenses,
    bool? allowViewInvoicesHistory,
    bool? allowManualDiscount,
    bool? allowViewPurchases,
    double? maxDiscountPercent,
    bool? preventBelowCostSale,
  }) {
    return CashierPermissionsConfig(
      allowCreditSale: allowCreditSale ?? this.allowCreditSale,
      allowInstallments: allowInstallments ?? this.allowInstallments,
      allowGoodsIntake: allowGoodsIntake ?? this.allowGoodsIntake,
      allowManageCustomers: allowManageCustomers ?? this.allowManageCustomers,
      allowCashExpenses: allowCashExpenses ?? this.allowCashExpenses,
      allowViewInvoicesHistory:
          allowViewInvoicesHistory ?? this.allowViewInvoicesHistory,
      allowManualDiscount: allowManualDiscount ?? this.allowManualDiscount,
      allowViewPurchases: allowViewPurchases ?? this.allowViewPurchases,
      maxDiscountPercent: maxDiscountPercent ?? this.maxDiscountPercent,
      preventBelowCostSale: preventBelowCostSale ?? this.preventBelowCostSale,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'allowCreditSale': allowCreditSale,
      'allowInstallments': allowInstallments,
      'allowGoodsIntake': allowGoodsIntake,
      'allowManageCustomers': allowManageCustomers,
      'allowCashExpenses': allowCashExpenses,
      'allowViewInvoicesHistory': allowViewInvoicesHistory,
      'allowManualDiscount': allowManualDiscount,
      'allowViewPurchases': allowViewPurchases,
      'maxDiscountPercent': maxDiscountPercent,
      'preventBelowCostSale': preventBelowCostSale,
    };
  }

  factory CashierPermissionsConfig.fromMap(Map<String, dynamic> map) {
    final maxPct = (map['maxDiscountPercent'] as num?)?.toDouble() ?? 100.0;
    return CashierPermissionsConfig(
      allowCreditSale: map['allowCreditSale'] as bool? ?? false,
      allowInstallments: map['allowInstallments'] as bool? ?? false,
      allowGoodsIntake: map['allowGoodsIntake'] as bool? ?? false,
      allowManageCustomers: map['allowManageCustomers'] as bool? ?? true,
      allowCashExpenses: map['allowCashExpenses'] as bool? ?? false,
      allowViewInvoicesHistory:
          map['allowViewInvoicesHistory'] as bool? ?? false,
      allowManualDiscount: map['allowManualDiscount'] as bool? ?? false,
      allowViewPurchases: map['allowViewPurchases'] as bool? ?? false,
      maxDiscountPercent: maxPct.clamp(0.0, 100.0),
      preventBelowCostSale: map['preventBelowCostSale'] as bool? ?? false,
    );
  }

  String toJson() => jsonEncode(toMap());

  factory CashierPermissionsConfig.fromJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) {
        return CashierPermissionsConfig.fromMap(decoded);
      }
    } catch (_) {}
    return const CashierPermissionsConfig();
  }
}

