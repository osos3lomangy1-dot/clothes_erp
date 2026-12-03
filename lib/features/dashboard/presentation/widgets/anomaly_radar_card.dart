import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/anomaly_radar_service.dart';

/// Compact calm 2-color header badge for Owner Anomaly Radar.
///
/// Tapping opens a clean modal listing all detected alerts alongside their
/// concrete [AnomalyEvidenceItem] records and deep-link navigation actions.
class AnomalyRadarCard extends StatefulWidget {
  final List<AnomalyAlert>? anomaliesOverride;
  final int refreshTrigger;
  final void Function(AnomalyAlert alert)? onNavigateToType;
  final void Function(String contractId)? onOpenInstallmentContract;

  const AnomalyRadarCard({
    super.key,
    this.anomaliesOverride,
    this.refreshTrigger = 0,
    this.onNavigateToType,
    this.onOpenInstallmentContract,
  });

  @override
  State<AnomalyRadarCard> createState() => _AnomalyRadarCardState();
}

class _AnomalyRadarCardState extends State<AnomalyRadarCard> {
  late Future<List<AnomalyAlert>> _future;
  StreamSubscription<void>? _dbSub;
  Timer? _debounce;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
    _subscribeDbWatcher();
  }

  @override
  void didUpdateWidget(covariant AnomalyRadarCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger ||
        oldWidget.anomaliesOverride != widget.anomaliesOverride) {
      _future = _load();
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
            _future = _load();
          });
        }
      });
    });
  }

  Future<List<AnomalyAlert>> _load() {
    if (widget.anomaliesOverride != null) {
      return Future.value(widget.anomaliesOverride!);
    }
    if (!getIt.isRegistered<AnomalyRadarService>()) {
      return Future.value(const []);
    }
    return getIt<AnomalyRadarService>().scanRecentAnomalies(days: 30);
  }

  String _explainAlertType(AnomalyAlert alert) {
    return switch (alert.type) {
      AnomalyType.shiftDifference =>
        'فرق مالي عند تقفيل وردية يتطلب مراجعة سجل الورديات وجرد الدرج.',
      AnomalyType.inventoryAdjustment =>
        'تسويات مخزنية سالبة مرصودة خلال آخر 30 يوماً.',
      AnomalyType.returnsAnomaly =>
        'مرتجعات مرتفعة مقارنة بالمعتاد خلال الفترة.',
      AnomalyType.largeDiscount =>
        'فواتير بخصومات كبيرة (25% فأكثر) تستحق المراجعة.',
      AnomalyType.installmentWaiver =>
        'عمليات سماح/إعفاء مسجلة بعد إنشاء عقود تقسيط ما زالت سارية.',
      AnomalyType.general =>
        'مؤشر رقابي مرصود خلال آخر 30 يوماً يتطلب مراجعة سريعة.',
    };
  }

  Future<void> _openRadarDialog(
    BuildContext context,
    List<AnomalyAlert> alerts,
  ) {
    return showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        key: const Key('anomaly_radar_dialog'),
        backgroundColor: AppColors.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.outlineVariant),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                alerts.isEmpty ? Icons.verified_user_rounded : Icons.radar_rounded,
                color: AppColors.primary,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'رادار المراقبة للمالك (آخر 30 يوماً)',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.bold,
                      color: AppColors.onSurface,
                    ),
                  ),
                  Text(
                    alerts.isEmpty
                        ? 'الوضع مستقر — لا توجد تنبيهات مرصودة'
                        : 'تم رصد ${alerts.length} مؤشر — اضغط على العملية للفتح أو الانتقال',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.onSurfaceVariant,
                      fontWeight: FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 540,
          child: alerts.isEmpty
              ? Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: const Text(
                    'الرادار الرقابي: الوضع مستقر — لا توجد تنبيهات خلال آخر 30 يوماً.',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onSurface,
                    ),
                  ),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: alerts.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final alert = entry.value;
                        final isCritical =
                            alert.severity == AnomalySeverity.critical;
                        final severityText = switch (alert.severity) {
                          AnomalySeverity.critical => 'حرج',
                          AnomalySeverity.warning => 'تحذير',
                          AnomalySeverity.info => 'معلومة',
                        };
                        final icon = switch (alert.severity) {
                          AnomalySeverity.critical => Icons.error_outline_rounded,
                          AnomalySeverity.warning => Icons.warning_amber_rounded,
                          AnomalySeverity.info => Icons.info_outline_rounded,
                        };
                        final dateStr =
                            DateFormat('yyyy/MM/dd').format(alert.occurredAt);

                        return Container(
                          key: Key('anomaly_alert_row_$idx'),
                          margin: EdgeInsets.only(
                            bottom: idx == alerts.length - 1 ? 0 : 12,
                          ),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceContainerLowest,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.outlineVariant),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(icon, size: 18, color: AppColors.primary),
                                  if (isCritical) ...[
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
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      alert.title,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13.5,
                                        color: AppColors.onSurface,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.surfaceContainerLowest,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: AppColors.outlineVariant,
                                      ),
                                    ),
                                    child: Text(
                                      '$severityText · $dateStr',
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                alert.detail,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.onSurface,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _explainAlertType(alert),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.onSurfaceVariant,
                                ),
                              ),
                              if (alert.items.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                ...alert.items.asMap().entries.map((itemEntry) {
                                  final itemIdx = itemEntry.key;
                                  final item = itemEntry.value;
                                  final canOpenContract =
                                      alert.type ==
                                          AnomalyType.installmentWaiver &&
                                      item.targetId != null &&
                                      widget.onOpenInstallmentContract != null;
                                  final itemDate = DateFormat('yyyy/MM/dd')
                                      .format(item.occurredAt);
                                  return Padding(
                                    padding: EdgeInsets.only(
                                      bottom:
                                          itemIdx == alert.items.length - 1
                                              ? 0
                                              : 6,
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      borderRadius: BorderRadius.circular(8),
                                      child: InkWell(
                                        key: Key(
                                          'radar_evidence_item_${idx}_$itemIdx',
                                        ),
                                        onTap: canOpenContract
                                            ? () {
                                                Navigator.of(dialogCtx).pop();
                                                widget
                                                    .onOpenInstallmentContract!(
                                                  item.targetId!,
                                                );
                                              }
                                            : null,
                                        borderRadius: BorderRadius.circular(8),
                                        child: Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppColors.primary
                                                .withValues(alpha: 0.03),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: AppColors.outlineVariant,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      item.title,
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color:
                                                            AppColors.onSurface,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      item.subtitle,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        color: AppColors
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                itemDate,
                                                style: const TextStyle(
                                                  fontSize: 10.5,
                                                  color: AppColors
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                              if (canOpenContract) ...[
                                                const SizedBox(width: 6),
                                                Icon(
                                                  Icons
                                                      .arrow_forward_ios_rounded,
                                                  size: 11,
                                                  color: AppColors.primary,
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }),
                              ],
                              if (widget.onNavigateToType != null) ...[
                                const SizedBox(height: 8),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: TextButton.icon(
                                    key: Key('radar_alert_navigate_btn_$idx'),
                                    onPressed: () {
                                      Navigator.of(dialogCtx).pop();
                                      widget.onNavigateToType!(alert);
                                    },
                                    icon: const Icon(
                                      Icons.open_in_new_rounded,
                                      size: 15,
                                    ),
                                    label: const Text('الانتقال للشاشة المختصة'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<AnomalyAlert>>(
      future: _future,
      builder: (context, snapshot) {
        final alerts = widget.anomaliesOverride ??
            snapshot.data ??
            const <AnomalyAlert>[];
        final isLoading = widget.anomaliesOverride == null &&
            snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData;
        final hasAlerts = alerts.isNotEmpty;
        final hasCritical = alerts.any(
          (a) => a.severity == AnomalySeverity.critical,
        );

        final badgeLabel = isLoading
            ? 'رادار...'
            : (hasAlerts ? 'رادار المراقبة (${alerts.length})' : 'رادار: سليم');

        return Tooltip(
          message: hasAlerts
              ? 'اضغط لعرض ${alerts.length} تنبيه رقابي'
              : 'الرادار الرقابي: الوضع مستقر — لا توجد تنبيهات',
          child: Material(
            key: const Key('anomaly_radar_card'),
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              key: const Key('anomaly_radar_header_badge'),
              onTap: isLoading ? null : () => _openRadarDialog(context, alerts),
              onHover: (v) => setState(() => _hovered = v),
              borderRadius: BorderRadius.circular(20),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _hovered
                      ? AppColors.primary.withValues(alpha: 0.06)
                      : AppColors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: _hovered
                        ? AppColors.primary
                        : AppColors.outlineVariant,
                  ),
                ),
                child: Row(
                  key: hasAlerts
                      ? const Key('anomaly_radar_active_row')
                      : const Key('anomaly_radar_compact_row'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isLoading)
                      const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    else
                      Icon(
                        hasAlerts
                            ? Icons.radar_rounded
                            : Icons.verified_user_rounded,
                        size: 15,
                        color: AppColors.primary,
                      ),
                    if (hasAlerts) ...[
                      const SizedBox(width: 5),
                      Container(
                        key: const Key('anomaly_radar_dot'),
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: hasCritical
                              ? AppColors.error
                              : AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    Text(
                      badgeLabel,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
