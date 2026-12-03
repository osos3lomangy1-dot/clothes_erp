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

/// Compact calm 2-color header status badge for overall store health.
class StoreHealthSummaryCard extends StatefulWidget {
  final DashboardStatsEntity stats;
  final List<AnomalyAlert>? anomaliesOverride;
  final int refreshTrigger;
  final bool compact;
  final VoidCallback? onOpenInstallments;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenReports;

  const StoreHealthSummaryCard({
    super.key,
    required this.stats,
    this.anomaliesOverride,
    this.refreshTrigger = 0,
    this.compact = true,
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
        final badgeText = switch (eval.level) {
          StoreHealthLevel.excellent => 'صحة المتجر: مستقر',
          StoreHealthLevel.needsAttention => 'صحة المتجر: يحتاج متابعة',
          StoreHealthLevel.critical => 'صحة المتجر: تنبيهات هامة',
        };

        return Tooltip(
          message:
              '${eval.label} · متأخرات: ${widget.stats.overdueInstallmentsCount} · نواقص: ${widget.stats.lowStockCount}',
          child: Container(
            key: const Key('store_health_summary_card'),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(eval.icon, size: 15, color: AppColors.primary),
                if (eval.level != StoreHealthLevel.excellent) ...[
                  const SizedBox(width: 5),
                  Container(
                    key: eval.level == StoreHealthLevel.critical
                        ? const Key('health_critical_dot')
                        : const Key('health_attention_dot'),
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: eval.level == StoreHealthLevel.critical
                          ? AppColors.error
                          : AppColors.warning,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Text(
                  badgeText,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurface,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
