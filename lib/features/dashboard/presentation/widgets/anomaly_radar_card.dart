import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/anomaly_radar_service.dart';

class AnomalyRadarCard extends StatefulWidget {
  const AnomalyRadarCard({super.key});

  @override
  State<AnomalyRadarCard> createState() => _AnomalyRadarCardState();
}

class _AnomalyRadarCardState extends State<AnomalyRadarCard> {
  late Future<List<AnomalyAlert>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<List<AnomalyAlert>> _load() {
    if (!getIt.isRegistered<AnomalyRadarService>()) {
      return Future.value(const []);
    }
    return getIt<AnomalyRadarService>().scanRecentAnomalies(days: 30);
  }

  void _refresh() {
    setState(() {
      _future = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<AnomalyAlert>>(
      future: _future,
      builder: (context, snapshot) {
        final alerts = snapshot.data ?? const <AnomalyAlert>[];
        final isLoading = snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData;
        final hasAlerts = alerts.isNotEmpty;

        return Container(
          key: const Key('anomaly_radar_card'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: hasAlerts
                  ? AppColors.warning.withValues(alpha: 0.45)
                  : AppColors.outlineVariant,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: (hasAlerts ? AppColors.warning : AppColors.success)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      hasAlerts
                          ? Icons.radar_rounded
                          : Icons.verified_user_rounded,
                      size: 20,
                      color: hasAlerts ? AppColors.warning : AppColors.success,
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
                          ),
                        ),
                        Text(
                          hasAlerts
                              ? 'تم رصد ${alerts.length} مؤشر يتطلب مراجعة سريعة'
                              : 'مراقبة فروقات الورديات، تسويات المخزون، المرتجعات، والخصومات',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'تحديث الرادار',
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (alerts.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        size: 18,
                        color: AppColors.success,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'الوضع طبيعي: لا توجد مؤشرات غير معتادة خلال آخر 30 يوماً',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Column(
                  children: alerts.take(8).map((a) {
                    final (Color c, IconData ic) = switch (a.severity) {
                      AnomalySeverity.critical => (
                          AppColors.error,
                          Icons.error_outline_rounded,
                        ),
                      AnomalySeverity.warning => (
                          AppColors.warning,
                          Icons.warning_amber_rounded,
                        ),
                      AnomalySeverity.info => (
                          AppColors.primary,
                          Icons.info_outline_rounded,
                        ),
                    };
                    final dateStr = DateFormat('yyyy/MM/dd').format(a.occurredAt);
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: c.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.withValues(alpha: 0.25)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(ic, size: 18, color: c),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  a.title,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12.5,
                                    color: c,
                                  ),
                                ),
                                Text(
                                  a.detail,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            dateStr,
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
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

