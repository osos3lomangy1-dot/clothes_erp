import 'package:equatable/equatable.dart';
import '../../../product_variants/domain/entities/variant_entity.dart';
import '../../../reports/domain/entities/top_product_report_entity.dart';
import 'sales_chart_point_entity.dart';

class DashboardStatsEntity extends Equatable {
  final int todaySales; // in piasters
  final int todayTransactions;
  final int todayCost; // in piasters
  final int todayExpenses; // in piasters
  final int todayEstimatedNetProfit; // in piasters (Sales - Cost - Expenses)
  final int todayReturnsTotal; // in piasters
  final int todayReturnsCount;

  // Shift & Live Cash
  final bool hasActiveShift;
  final String? activeCashierName;
  final int activeShiftOpeningBalance; // in piasters
  final int liveDrawerCash; // in piasters

  // Alerts & Debts
  final int lowStockCount;
  final List<VariantEntity> lowStockVariants;
  final int overdueInstallmentsCount;
  final int overdueInstallmentsAmount; // in piasters
  final int totalSupplierDebts; // in piasters
  final int totalCustomerCreditDebts; // in piasters

  // Charts & Breakdowns
  final List<DailySalesPointEntity> last7DaysSales;
  final List<HourlySalesPointEntity> todayHourlySales;
  final Map<String, int> todayPaymentBreakdown;
  final List<TopProductReportEntity> todayTopProducts;

  // Task 31/32: Yesterday comparison & Inventory Cost Capital
  final int yesterdaySales; // in piasters
  final int yesterdayNetProfit; // in piasters
  final int inventoryCostCapitalPiasters; // in piasters

  // Owner & Analyst KPIs (default 0 to preserve test compatibility)
  final int todayInstallmentsCollected; // in piasters
  final int monthInstallmentsCollected; // in piasters
  final int totalInstallmentsOutstanding; // in piasters
  final int deadStockValuePiasters; // in piasters (no sales in 60+ days)
  final int deadStockCount;

  const DashboardStatsEntity({
    this.todaySales = 0,
    this.todayTransactions = 0,
    this.todayCost = 0,
    this.todayExpenses = 0,
    this.todayEstimatedNetProfit = 0,
    this.todayReturnsTotal = 0,
    this.todayReturnsCount = 0,
    this.hasActiveShift = false,
    this.activeCashierName,
    this.activeShiftOpeningBalance = 0,
    this.liveDrawerCash = 0,
    this.lowStockCount = 0,
    this.lowStockVariants = const [],
    this.overdueInstallmentsCount = 0,
    this.overdueInstallmentsAmount = 0,
    this.totalSupplierDebts = 0,
    this.totalCustomerCreditDebts = 0,
    this.last7DaysSales = const [],
    this.todayHourlySales = const [],
    this.todayPaymentBreakdown = const {},
    this.todayTopProducts = const [],
    this.yesterdaySales = 0,
    this.yesterdayNetProfit = 0,
    this.inventoryCostCapitalPiasters = 0,
    this.todayInstallmentsCollected = 0,
    this.monthInstallmentsCollected = 0,
    this.totalInstallmentsOutstanding = 0,
    this.deadStockValuePiasters = 0,
    this.deadStockCount = 0,
  });

  @override
  List<Object?> get props => [
        todaySales,
        todayTransactions,
        todayCost,
        todayExpenses,
        todayEstimatedNetProfit,
        todayReturnsTotal,
        todayReturnsCount,
        hasActiveShift,
        activeCashierName,
        activeShiftOpeningBalance,
        liveDrawerCash,
        lowStockCount,
        lowStockVariants,
        overdueInstallmentsCount,
        overdueInstallmentsAmount,
        totalSupplierDebts,
        totalCustomerCreditDebts,
        last7DaysSales,
        todayHourlySales,
        todayPaymentBreakdown,
        todayTopProducts,
        yesterdaySales,
        yesterdayNetProfit,
        inventoryCostCapitalPiasters,
        todayInstallmentsCollected,
        monthInstallmentsCollected,
        totalInstallmentsOutstanding,
        deadStockValuePiasters,
        deadStockCount,
      ];

  /// Net financial position: drawer cash + receivables (installments + credit) - supplier debts
  int get netFinancialPositionPiasters =>
      liveDrawerCash +
      totalInstallmentsOutstanding +
      totalCustomerCreditDebts -
      totalSupplierDebts;

  /// Net today sales after returns (computed, not stored to avoid breaking old tests)
  int get netTodaySalesAfterReturns => (todaySales - todayReturnsTotal).clamp(0, 1 << 60);

  double get todayProfitMarginPercent =>
      netTodaySalesAfterReturns > 0 ? (todayEstimatedNetProfit / netTodaySalesAfterReturns) * 100 : 0.0;

  double? get todaySalesGrowthPercent {
    if (yesterdaySales <= 0) return null;
    return ((todaySales - yesterdaySales) / yesterdaySales) * 100;
  }

  double? get todayNetProfitGrowthPercent {
    if (yesterdayNetProfit == 0) return null;
    return ((todayEstimatedNetProfit - yesterdayNetProfit) / yesterdayNetProfit.abs()) * 100;
  }
}
