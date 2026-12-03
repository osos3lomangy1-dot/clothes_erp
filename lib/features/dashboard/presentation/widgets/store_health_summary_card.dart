import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/anomaly_radar_service.dart';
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
  final VoidCallback? onOpenInstallments;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenReports;
  final VoidCallback? onOpenRadar;

  const StoreHealthSummaryCard({
    super.key,
    required this.stats,
    this.anomaliesOverride,
    this.onOpenInstallments,
    this.onOpenInventory,
    this.onOpenReports,
    this.onOpenRadar,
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

        final overdueCount = widget.stats.overdueInstallmentsCount;
        final lowStockCount = widget.stats.lowStockCount;

        return Container(
          key: const Key('store_health_summary_card'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
              colors: [
                eval.color.withValues(alpha: 0.05),
                AppColors.surface,
              ],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: eval.color.withValues(alpha: 0.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: eval.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(eval.icon, size: 19, color: eval.color),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'مؤشر صحة المتجر اليوم',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: eval.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: eval.color.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      eval.label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: eval.color,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _InteractiveHealthChip(
                    key: const Key('health_installments_chip'),
                    icon: Icons.payments_outlined,
                    label: overdueCount > 0
                        ? 'مراجعة الأقساط المتأخرة ($overdueCount)'
                        : 'متابعة الأقساط والتحصيل',
                    accentColor:
                        overdueCount > 0 ? AppColors.error : AppColors.primary,
                    onTap: widget.onOpenInstallments,
                  ),
                  _InteractiveHealthChip(
                    key: const Key('health_inventory_chip'),
                    icon: Icons.inventory_2_outlined,
                    label: lowStockCount > 0
                        ? 'نواقص المخزون ($lowStockCount)'
                        : 'مراجعة المخزون والأرصدة',
                    accentColor:
                        lowStockCount > 0 ? AppColors.warning : AppColors.primary,
                    onTap: widget.onOpenInventory,
                  ),
                  _InteractiveHealthChip(
                    key: const Key('health_reports_chip'),
                    icon: Icons.analytics_outlined,
                    label: 'تقارير المبيعات والأرباح',
                    accentColor: AppColors.secondary,
                    onTap: widget.onOpenReports,
                  ),
                  _InteractiveHealthChip(
                    key: const Key('health_radar_chip'),
                    icon: Icons.radar_rounded,
                    label: alerts.isEmpty
                        ? 'رادار المراقبة: مستقر (0)'
                        : 'تنبيهات الرادار (${alerts.length})',
                    accentColor:
                        alerts.isEmpty ? AppColors.success : AppColors.warning,
                    onTap: widget.onOpenRadar,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _InteractiveHealthChip extends StatefulWidget {
  final IconData icon;
  final String label;
  final Color accentColor;
  final VoidCallback? onTap;

  const _InteractiveHealthChip({
    super.key,
    required this.icon,
    required this.label,
    required this.accentColor,
    this.onTap,
  });

  @override
  State<_InteractiveHealthChip> createState() => _InteractiveHealthChipState();
}

class _InteractiveHealthChipState extends State<_InteractiveHealthChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final clickable = widget.onTap != null;
    final bgColor = _hovered && clickable
        ? widget.accentColor.withValues(alpha: 0.1)
        : AppColors.background;
    final borderColor = _hovered && clickable
        ? widget.accentColor.withValues(alpha: 0.5)
        : AppColors.outlineVariant;

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: widget.onTap,
        onHover: clickable ? (v) => setState(() => _hovered = v) : null,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 15, color: widget.accentColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurface,
                  ),
                ),
              ),
              if (clickable) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 11,
                  color: _hovered
                      ? widget.accentColor
                      : AppColors.onSurfaceVariant,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
