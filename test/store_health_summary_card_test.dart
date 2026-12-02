import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:clothes_erp/features/dashboard/domain/entities/dashboard_stats_entity.dart';
import 'package:clothes_erp/features/dashboard/presentation/widgets/store_health_summary_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrapCard(Widget child, {double width = 1100}) {
    return MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SizedBox(
            width: width,
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    );
  }

  testWidgets('1. renders excellent status when no issues or alerts exist (0 overflows)', (tester) async {
    final errors = <FlutterErrorDetails>[];
    final prev = FlutterError.onError;
    FlutterError.onError = (d) {
      errors.add(d);
      prev?.call(d);
    };
    addTearDown(() => FlutterError.onError = prev);

    const stats = DashboardStatsEntity(
      todaySales: 500000,
      todayEstimatedNetProfit: 150000,
      lowStockCount: 0,
      overdueInstallmentsCount: 0,
    );

    await tester.pumpWidget(
      wrapCard(
        const StoreHealthSummaryCard(
          stats: stats,
          anomaliesOverride: [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ممتاز (كل المؤشرات مستقرة)'), findsOneWidget);
    expect(find.textContaining('5000.00'), findsOneWidget);
    expect(find.textContaining('1500.00'), findsOneWidget);
    expect(find.textContaining('مستقر (0 تنبيهات)'), findsOneWidget);
    expect(errors, isEmpty);
  });

  testWidgets('2. renders needsAttention status when low stock, 1 overdue, or warning alert exists', (tester) async {
    const stats = DashboardStatsEntity(
      todaySales: 200000,
      todayEstimatedNetProfit: 60000,
      lowStockCount: 3,
      overdueInstallmentsCount: 1,
    );

    await tester.pumpWidget(
      wrapCard(
        StoreHealthSummaryCard(
          stats: stats,
          anomaliesOverride: [
            AnomalyAlert(
              severity: AnomalySeverity.warning,
              title: 'خصومات كبيرة',
              detail: 'خصم 30%',
              occurredAt: DateTime(2026, 12, 2),
            ),
          ],
        ),
        width: 420,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('يحتاج متابعة'), findsOneWidget);
    expect(find.textContaining('متأخرات الأقساط: 1 | نواقص المخزون: 3'), findsOneWidget);
    expect(find.textContaining('1 تنبيه'), findsOneWidget);
  });

  testWidgets('3. renders critical status when critical radar alert or multiple overdues exist', (tester) async {
    const stats = DashboardStatsEntity(
      todaySales: 100000,
      todayEstimatedNetProfit: 20000,
      lowStockCount: 2,
      overdueInstallmentsCount: 3,
    );

    await tester.pumpWidget(
      wrapCard(
        StoreHealthSummaryCard(
          stats: stats,
          anomaliesOverride: [
            AnomalyAlert(
              severity: AnomalySeverity.critical,
              title: 'عجز عند إغلاق وردية',
              detail: 'عجز 150.00 ج.م',
              occurredAt: DateTime(2026, 12, 2),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تنبيهات هامة'), findsOneWidget);
  });
}

