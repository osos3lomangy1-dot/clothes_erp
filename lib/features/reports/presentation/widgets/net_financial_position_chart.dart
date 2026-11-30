import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/utils/money.dart';
import '../../../dashboard/data/datasources/dashboard_local_data_source.dart';
import '../../../dashboard/domain/entities/dashboard_stats_entity.dart';

class NetFinancialPositionChart extends StatefulWidget {
  const NetFinancialPositionChart({super.key});

  @override
  State<NetFinancialPositionChart> createState() =>
      _NetFinancialPositionChartState();
}

class _NetFinancialPositionChartState extends State<NetFinancialPositionChart> {
  late Future<DashboardStatsEntity> _statsFuture;
  bool _showPieMode = false;
  int _touchedIndex = -1;

  @override
  void initState() {
    super.initState();
    _statsFuture = _loadStats();
  }

  Future<DashboardStatsEntity> _loadStats() {
    if (getIt.isRegistered<DashboardLocalDataSource>()) {
      return getIt<DashboardLocalDataSource>().getDashboardStats();
    }
    return Future.value(const DashboardStatsEntity());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DashboardStatsEntity>(
      future: _statsFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          );
        }

        final stats = snapshot.data ?? const DashboardStatsEntity();
        final drawerCash = stats.liveDrawerCash;
        final installments = stats.totalInstallmentsOutstanding;
        final creditDebts = stats.totalCustomerCreditDebts;
        final inventoryCapital = stats.inventoryCostCapitalPiasters;
        final supplierDebts = stats.totalSupplierDebts;
        final netCashAndReceivables = stats.netFinancialPositionPiasters;
        final totalEquityWithStock = netCashAndReceivables + inventoryCapital;
        final totalAssets =
            drawerCash + installments + creditDebts + inventoryCapital;
        final coverageText = supplierDebts > 0
            ? '${((drawerCash + installments + creditDebts) / supplierDebts).toStringAsFixed(2)}x'
            : 'مغطى بالكامل';
        final deadStockPct = inventoryCapital > 0
            ? (stats.deadStockValuePiasters / inventoryCapital) * 100
            : 0.0;

        final entries = <({
          String label,
          int amountPiasters,
          Color color,
          bool isLiability,
        })>[
          (
            label: 'السيولة بالدرج',
            amountPiasters: drawerCash,
            color: AppColors.secondary,
            isLiability: false,
          ),
          (
            label: 'مستحقات الأقساط',
            amountPiasters: installments,
            color: AppColors.primary,
            isLiability: false,
          ),
          (
            label: 'مديونيات الآجل',
            amountPiasters: creditDebts,
            color: AppColors.primary.withValues(alpha: 0.65),
            isLiability: false,
          ),
          (
            label: 'رأس مال المخزون',
            amountPiasters: inventoryCapital,
            color: AppColors.secondary.withValues(alpha: 0.65),
            isLiability: false,
          ),
          (
            label: 'ديون الموردين',
            amountPiasters: supplierDebts,
            color: AppColors.error,
            isLiability: true,
          ),
        ];

        final maxVal = entries.fold<double>(
          100.0,
          (m, e) {
            final egp = e.amountPiasters / 100.0;
            return egp > m ? egp : m;
          },
        );

        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: AppColors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.account_balance_rounded,
                        color: AppColors.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'تحليل صافي المركز المالي (الأصول مقابل الالتزامات)',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 15.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'السيولة والمستحقات ورأس مال المخزون مقارنةً بمديونية الموردين',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 11.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment<bool>(
                          value: false,
                          icon: Icon(Icons.bar_chart_rounded, size: 16),
                          label: Text(
                            'أعمدة',
                            style: TextStyle(fontFamily: 'Cairo', fontSize: 11),
                          ),
                        ),
                        ButtonSegment<bool>(
                          value: true,
                          icon: Icon(Icons.pie_chart_rounded, size: 16),
                          label: Text(
                            'توزيع',
                            style: TextStyle(fontFamily: 'Cairo', fontSize: 11),
                          ),
                        ),
                      ],
                      selected: {_showPieMode},
                      onSelectionChanged: (s) {
                        setState(() {
                          _showPieMode = s.first;
                          _touchedIndex = -1;
                        });
                      },
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: 'تحديث الأرقام',
                      onPressed: () =>
                          setState(() => _statsFuture = _loadStats()),
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Top KPI summary strip (Two-Color Rule)
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    _summaryPill(
                      label: 'صافي المركز (سيولة + ذمم)',
                      value: '${Money(netCashAndReceivables).toDisplay()} ج.م',
                      color: netCashAndReceivables >= 0
                          ? AppColors.secondary
                          : AppColors.error,
                    ),
                    _summaryPill(
                      label: 'إجمالي قيمة النشاط شاملة المخزون',
                      value: '${Money(totalEquityWithStock).toDisplay()} ج.م',
                      color: AppColors.primary,
                    ),
                    _summaryPill(
                      label: 'تغطية الموردين',
                      value: coverageText,
                      color: AppColors.secondary,
                    ),
                    _summaryPill(
                      label: 'المخزون الراكد (+60 يوم)',
                      value:
                          '${deadStockPct.toStringAsFixed(1)}% (${Money(stats.deadStockValuePiasters).toDisplay()} ج.م)',
                      color: AppColors.primary,
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Interactive Chart + Breakdown Side-by-Side on wide screens
                LayoutBuilder(
                  builder: (context, constraints) {
                    final chartWidget = SizedBox(
                      height: 240,
                      child: _showPieMode
                          ? _buildInteractivePie(entries, totalAssets)
                          : _buildInteractiveBar(entries, maxVal),
                    );
                    final legendWidget = _buildInteractiveBreakdown(
                      entries,
                      totalAssets,
                    );
                    if (constraints.maxWidth >= 820) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(flex: 3, child: chartWidget),
                          const SizedBox(width: 20),
                          Expanded(flex: 2, child: legendWidget),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        chartWidget,
                        const SizedBox(height: 16),
                        legendWidget,
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildInteractiveBar(
    List<({String label, int amountPiasters, Color color, bool isLiability})>
        entries,
    double maxVal,
  ) {
    return BarChart(
      BarChartData(
        maxY: maxVal * 1.18,
        barTouchData: BarTouchData(
          touchCallback: (event, response) {
            setState(() {
              if (!event.isInterestedForInteractions ||
                  response == null ||
                  response.spot == null) {
                _touchedIndex = -1;
              } else {
                _touchedIndex = response.spot!.touchedBarGroupIndex;
              }
            });
          },
          touchTooltipData: BarTouchTooltipData(
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final e = entries[groupIndex];
              return BarTooltipItem(
                '${e.label}\n${e.isLiability ? "− " : ""}${Money(e.amountPiasters).toDisplay()} ج.م',
                const TextStyle(
                  fontFamily: 'Cairo',
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              );
            },
          ),
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 56,
              getTitlesWidget: (val, _) => Text(
                val >= 1000
                    ? '${(val / 1000).toStringAsFixed(0)}k'
                    : val.toStringAsFixed(0),
                style: TextStyle(fontSize: 10, color: Colors.grey.shade600),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 34,
              getTitlesWidget: (val, _) {
                final idx = val.toInt();
                if (idx < 0 || idx >= entries.length) {
                  return const SizedBox.shrink();
                }
                final isHighlighted = idx == _touchedIndex;
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    entries[idx].label,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 10.5,
                      fontWeight:
                          isHighlighted ? FontWeight.bold : FontWeight.w500,
                      color: isHighlighted
                          ? entries[idx].color
                          : Colors.grey.shade700,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (v) => FlLine(
            color: Colors.grey.withValues(alpha: 0.15),
            strokeWidth: 1,
          ),
        ),
        borderData: FlBorderData(show: false),
        barGroups: [
          for (int i = 0; i < entries.length; i++)
            BarChartGroupData(
              x: i,
              barRods: [
                BarChartRodData(
                  toY: entries[i].amountPiasters / 100.0,
                  width: _touchedIndex == i ? 34 : 28,
                  color: entries[i].color,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(6),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildInteractivePie(
    List<({String label, int amountPiasters, Color color, bool isLiability})>
        entries,
    int totalAssets,
  ) {
    final totalAll = entries.fold<int>(0, (s, e) => s + e.amountPiasters);
    if (totalAll <= 0) {
      return const Center(
        child: Text(
          'لا توجد أرصدة مسجلة بعد',
          style: TextStyle(fontFamily: 'Cairo', color: Colors.grey),
        ),
      );
    }

    return PieChart(
      PieChartData(
        centerSpaceRadius: 48,
        sectionsSpace: 2,
        pieTouchData: PieTouchData(
          touchCallback: (event, response) {
            setState(() {
              if (!event.isInterestedForInteractions ||
                  response == null ||
                  response.touchedSection == null) {
                _touchedIndex = -1;
              } else {
                _touchedIndex = response.touchedSection!.touchedSectionIndex;
              }
            });
          },
        ),
        sections: [
          for (int i = 0; i < entries.length; i++)
            if (entries[i].amountPiasters > 0)
              PieChartSectionData(
                value: entries[i].amountPiasters.toDouble(),
                color: entries[i].color,
                radius: _touchedIndex == i ? 64 : 54,
                title:
                    '${((entries[i].amountPiasters / totalAll) * 100).toStringAsFixed(0)}%',
                titleStyle: const TextStyle(
                  fontFamily: 'Cairo',
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 11.5,
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildInteractiveBreakdown(
    List<({String label, int amountPiasters, Color color, bool isLiability})>
        entries,
    int totalAssets,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < entries.length; i++)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(
              () => _touchedIndex = _touchedIndex == i ? -1 : i,
            ),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 3),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _touchedIndex == i
                    ? entries[i].color.withValues(alpha: 0.1)
                    : AppColors.surfaceContainer,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _touchedIndex == i
                      ? entries[i].color.withValues(alpha: 0.4)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: entries[i].color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entries[i].label,
                      style: const TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${entries[i].isLiability ? "− " : ""}${Money(entries[i].amountPiasters).toDisplay()} ج.م',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: entries[i].isLiability
                          ? AppColors.error
                          : AppColors.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _summaryPill({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 10.5,
              color: Colors.grey.shade700,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 13.5,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
