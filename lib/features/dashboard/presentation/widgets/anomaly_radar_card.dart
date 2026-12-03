import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/anomaly_radar_service.dart';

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
        'رصد الرادار فرقاً مالياً عند تقفيل وردية. يُنصح بمراجعة سجل الورديات وجرد الدرج للتأكد من سبب العجز أو الزيادة.',
      AnomalyType.inventoryAdjustment =>
        'رصد الرادار تسويات مخزنية سالبة خلال الفترة. يُنصح بمراجعة سجل حركات المخزن أو إجراء جرد مخزني للتأكد من الأرصدة.',
      AnomalyType.returnsAnomaly =>
        'ارتفعت قيمة أو نسبة المرتجعات عن المعتاد. يُنصح بمراجعة سجل المرتجعات وأسباب الاسترجاع.',
      AnomalyType.largeDiscount =>
        'تم تسجيل فواتير بخصم 25% فأكثر. يُنصح بمراجعة تقارير المبيعات للتحقق من صلاحيات ومبررات الخصم.',
      AnomalyType.installmentWaiver =>
        'تم تسجيل عمليات سماح أو إعفاء في عقود التقسيط. يُنصح بمراجعة العقود وسجل الدفعات في شاشة التقسيط.',
      AnomalyType.general =>
        'مؤشر رقابي مرصود خلال آخر 30 يوماً يتطلب مراجعة سريعة من المدير.',
    };
  }

  Future<void> _showAlertDetailsDialog(
    BuildContext context,
    AnomalyAlert alert,
    IconData icon,
  ) {
    final dateStr = DateFormat('yyyy/MM/dd HH:mm').format(alert.occurredAt);
    final severityText = switch (alert.severity) {
      AnomalySeverity.critical => 'حرج',
      AnomalySeverity.warning => 'تحذير',
      AnomalySeverity.info => 'معلومة',
    };
    final isCritical = alert.severity == AnomalySeverity.critical;

    return showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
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
              child: Icon(icon, color: AppColors.primary, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                alert.title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: AppColors.onSurface,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.outlineVariant),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isCritical) ...[
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: AppColors.error,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    severityText,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: AppColors.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.outlineVariant),
              ),
              child: Text(
                alert.detail,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _explainAlertType(alert),
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'التاريخ المسجل: $dateStr',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.onSurfaceVariant,
              ),
            ),
            if (alert.items.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'العمليات المرصودة:',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                  color: AppColors.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: alert.items.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final item = entry.value;
                      final canOpenContract =
                          alert.type == AnomalyType.installmentWaiver &&
                          item.targetId != null &&
                          widget.onOpenInstallmentContract != null;
                      final itemDate = DateFormat(
                        'yyyy/MM/dd',
                      ).format(item.occurredAt);
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: idx == alert.items.length - 1 ? 0 : 6,
                        ),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          child: InkWell(
                            key: Key('radar_evidence_item_$idx'),
                            onTap: canOpenContract
                                ? () {
                                    Navigator.of(dialogCtx).pop();
                                    widget.onOpenInstallmentContract!(
                                      item.targetId!,
                                    );
                                  }
                                : null,
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.surfaceContainerLowest,
                                borderRadius: BorderRadius.circular(8),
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
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.bold,
                                            color: AppColors.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          item.subtitle,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: AppColors.onSurfaceVariant,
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
                                      color: AppColors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (canOpenContract) ...[
                                    const SizedBox(width: 6),
                                    Icon(
                                      Icons.arrow_forward_ios_rounded,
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
                    }).toList(),
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('إغلاق'),
          ),
          if (widget.onNavigateToType != null)
            FilledButton.icon(
              key: const Key('radar_alert_navigate_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                widget.onNavigateToType!(alert);
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('الانتقال للشاشة المختصة'),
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

        if (!isLoading && alerts.isEmpty) {
          return Container(
            key: const Key('anomaly_radar_card'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.outlineVariant),
            ),
            child: Row(
              key: const Key('anomaly_radar_compact_row'),
              children: [
                Icon(
                  Icons.verified_user_rounded,
                  size: 18,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'الرادار الرقابي: الوضع مستقر — لا توجد تنبيهات',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onSurface,
                    ),
                  ),
                ),
                const Text(
                  'آخر 30 يوماً',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          );
        }

        return Container(
          key: const Key('anomaly_radar_card'),
          padding: const EdgeInsets.all(16),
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
                    child: Icon(
                      Icons.radar_rounded,
                      size: 19,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'رادار المراقبة للمالك (آخر 30 يوماً)',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: AppColors.onSurface,
                          ),
                        ),
                        Text(
                          isLoading
                              ? 'جارٍ فحص المؤشرات الرقابية...'
                              : 'تم رصد ${alerts.length} مؤشر — اضغط على أي صف للتفاصيل والانتقال',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else
                Column(
                  children: alerts.take(8).toList().asMap().entries.map((entry) {
                    final idx = entry.key;
                    final a = entry.value;
                    final IconData ic = switch (a.severity) {
                      AnomalySeverity.critical => Icons.error_outline_rounded,
                      AnomalySeverity.warning => Icons.warning_amber_rounded,
                      AnomalySeverity.info => Icons.info_outline_rounded,
                    };
                    final dateStr = DateFormat('yyyy/MM/dd').format(a.occurredAt);
                    return _InteractiveAlertRow(
                      key: Key('anomaly_alert_row_$idx'),
                      alert: a,
                      icon: ic,
                      dateText: dateStr,
                      onTap: () => _showAlertDetailsDialog(context, a, ic),
                    );
                  }).toList(),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _InteractiveAlertRow extends StatefulWidget {
  final AnomalyAlert alert;
  final IconData icon;
  final String dateText;
  final VoidCallback onTap;

  const _InteractiveAlertRow({
    super.key,
    required this.alert,
    required this.icon,
    required this.dateText,
    required this.onTap,
  });

  @override
  State<_InteractiveAlertRow> createState() => _InteractiveAlertRowState();
}

class _InteractiveAlertRowState extends State<_InteractiveAlertRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isCritical = widget.alert.severity == AnomalySeverity.critical;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: widget.onTap,
          onHover: (v) => setState(() => _hovered = v),
          borderRadius: BorderRadius.circular(10),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: _hovered
                  ? AppColors.primary.withValues(alpha: 0.05)
                  : AppColors.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _hovered ? AppColors.primary : AppColors.outlineVariant,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(widget.icon, size: 18, color: AppColors.primary),
                if (isCritical) ...[
                  const SizedBox(width: 6),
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.alert.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                          color: AppColors.onSurface,
                        ),
                      ),
                      Text(
                        widget.alert.detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  widget.dateText,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 12,
                  color: _hovered
                      ? AppColors.primary
                      : AppColors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
