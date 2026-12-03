import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/database/app_database.dart';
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
  final int refreshTrigger;
  final VoidCallback? onOpenInstallments;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenReports;

  const StoreHealthSummaryCard({
    super.key,
    required this.stats,
    this.anomaliesOverride,
    this.refreshTrigger = 0,
    this.onOpenInstallments,
    this.onOpenInventory,
    this.onOpenReports,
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
  StreamSubscription<void>? _dbSub;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _radarFuture = _loadAlerts();
    _subscribeDbWatcher();
  }

  @override
  void didUpdateWidget(covariant StoreHealthSummaryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger ||
        oldWidget.anomaliesOverride != widget.anomaliesOverride) {
      _radarFuture = _loadAlerts();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _dbSub?.cancel();
    super.dispose();
  }

  void _subscribeDbWatcher() {
    if (widget.anomaliesOverride != null || !getIt.isRegistered<AppDatabase>()) {
      return;
    }
    _dbSub = AnomalyRadarService.watchDatabaseChanges(
      getIt<AppDatabase>(),
    ).listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 250), () {
        if (mounted) {
          setState(() {
            _radarFuture = _loadAlerts();
          });
        }
      });
    });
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
            color: AppColors.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(eval.icon, size: 19, color: AppColors.primary),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'مؤشر صحة المتجر اليوم',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: AppColors.onSurface,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.outlineVariant),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (eval.level == StoreHealthLevel.critical) ...[
                          Container(
                            key: const Key('health_critical_dot'),
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: AppColors.error,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          eval.label,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.onSurface,
                          ),
                        ),
                      ],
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
                    hasAttentionDot: overdueCount > 0,
                    onTap: widget.onOpenInstallments,
                  ),
                  _InteractiveHealthChip(
                    key: const Key('health_inventory_chip'),
                    icon: Icons.inventory_2_outlined,
                    label: lowStockCount > 0
                        ? 'نواقص المخزون ($lowStockCount)'
                        : 'مراجعة المخزون والأرصدة',
                    hasAttentionDot: lowStockCount > 0,
                    onTap: widget.onOpenInventory,
                  ),
                  _InteractiveHealthChip(
                    key: const Key('health_reports_chip'),
                    icon: Icons.analytics_outlined,
                    label: 'تقارير المبيعات والأرباح',
                    onTap: widget.onOpenReports,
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
  final bool hasAttentionDot;
  final VoidCallback? onTap;

  const _InteractiveHealthChip({
    super.key,
    required this.icon,
    required this.label,
    this.hasAttentionDot = false,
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
        ? AppColors.primary.withValues(alpha: 0.06)
        : AppColors.surfaceContainerLowest;
    final borderColor =
        _hovered && clickable ? AppColors.primary : AppColors.outlineVariant;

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
              Icon(widget.icon, size: 15, color: AppColors.primary),
              if (widget.hasAttentionDot) ...[
                const SizedBox(width: 5),
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: AppColors.error,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.label,
                  style: const TextStyle(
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
                      ? AppColors.primary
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
