import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/anomaly_radar_service.dart';
import '../../../../core/utils/money.dart';
import '../../domain/entities/dashboard_stats_entity.dart';

enum StoreHealthLevel { excellent, needsAttention, critical }

class StoreHealthEvaluation {
  final StoreHealthLevel level;
  final String label;
  final Color color;
  final IconData icon;

  const StoreHealthEvaluation({
    required this.level,
    required this.label,
    required this.color,
    required this.icon,
  });
}

class StoreHealthSummaryCard extends StatefulWidget {
  final DashboardStatsEntity stats;
  final List<AnomalyAlert>? anomaliesOverride;

  const StoreHealthSummaryCard({
    super.key,
    required this.stats,
    this.anomaliesOverride,
  });

  static StoreHealthEvaluation evaluate(
    DashboardStatsEntity stats,
    List<AnomalyAlert> alerts,
  ) {
    final hasCriticalRadar = alerts.any(
      (a) => a.severity == AnomalySeverity.critical,
    );
    final hasHeavyIssues =
        stats.overdueInstallmentsCount > 1 || stats.lowStockCount >= 10;

    if (hasCriticalRadar || hasHeavyIssues) {
      return const StoreHealthEvaluation(
        level: StoreHealthLevel.critical,
        label: 'تنبيهات هامة',
        color: AppColors.error,
        icon: Icons.error_outline_rounded,
      );
    }

    if (stats.lowStockCount > 0 ||
        stats.overdueInstallmentsCount > 0 ||
        alerts.isNotEmpty) {
      return const StoreHealthEvaluation(
        level: StoreHealthLevel.needsAttention,
        label: 'يحتاج متابعة',
        color: AppColors.warning,
        icon: Icons.warning_amber_rounded,
      );
    }

    return const StoreHealthEvaluation(
      level: StoreHealthLevel.excellent,
      label: 'ممتاز (كل المؤشرات مستقرة)',
      color: AppColors.success,
      icon: Icons.verified_rounded,
    );
  }

  @override
  State<StoreHealthSummaryCard> createState() => _StoreHealthSummaryCardState();
}

class _StoreHealthSummaryCardState extends State<StoreHealthSummaryCard> {
  late Future<List<AnomalyAlert>> _radarFuture;

  @override
  void initState() {
    super.initState();
    _radarFuture = _loadAlerts();
  }

  Future<List<AnomalyAlert>> _loadAlerts() {
    if (widget.anomaliesOverride != null) {
      return Future.value(widget.anomaliesOverride!);
    }
    if (!getIt.isRegistered<AnomalyRadarService>()) {
      return Future.value(const []);
    }
    return getIt<AnomalyRadarService>().scanRecentAnomalies(days: 30);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<AnomalyAlert>>(
      future: _radarFuture,
      builder: (context, snapshot) {
        final alerts = widget.anomaliesOverride ??
            snapshot.data ??
            const <AnomalyAlert>[];
        final eval = StoreHealthSummaryCard.evaluate(widget.stats, alerts);

        return Container(
          key: const Key('store_health_summary_card'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: eval.color.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: eval.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(eval.icon, size: 20, color: eval.color),
                  ),
                  const Text(
                    'مؤشر صحة المتجر اليوم',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14.5,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: eval.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: eval.color.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      eval.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: eval.color,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  _summaryPill(
                    icon: Icons.payments_outlined,
                    text:
                        'مبيعات اليوم: ${Money(widget.stats.todaySales).toDisplay()} ج.م | صافي الربح: ${Money(widget.stats.todayEstimatedNetProfit).toDisplay()} ج.م',
                  ),
                  _summaryPill(
                    icon: Icons.inventory_2_outlined,
                    text:
                        'متأخرات الأقساط: ${widget.stats.overdueInstallmentsCount} | نواقص المخزون: ${widget.stats.lowStockCount}',
                  ),
                  _summaryPill(
                    icon: Icons.radar_rounded,
                    text: alerts.isEmpty
                        ? 'رادار المراقبة: مستقر (0 تنبيهات)'
                        : 'رادار المراقبة: ${alerts.length} تنبيه',
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _summaryPill({required IconData icon, required String text}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: AppColors.primary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
