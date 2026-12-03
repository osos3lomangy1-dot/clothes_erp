import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:clothes_erp/features/dashboard/domain/entities/dashboard_stats_entity.dart';
import 'package:clothes_erp/features/dashboard/presentation/widgets/anomaly_radar_card.dart';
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

  testWidgets('1. renders excellent status when no issues or alerts exist (0 overflows) and no KPI duplication', (tester) async {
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
    expect(find.text('متابعة الأقساط والتحصيل'), findsOneWidget);
    expect(find.text('مراجعة المخزون والأرصدة'), findsOneWidget);
    expect(find.text('تقارير المبيعات والأرباح'), findsOneWidget);
    expect(find.text('رادار المراقبة: مستقر (0)'), findsOneWidget);
    expect(errors, isEmpty);
  });

  testWidgets('2. renders needsAttention status and triggers interactive chip callbacks on tap', (tester) async {
    const stats = DashboardStatsEntity(
      todaySales: 200000,
      todayEstimatedNetProfit: 60000,
      lowStockCount: 3,
      overdueInstallmentsCount: 1,
    );

    var openedInstallments = false;
    var openedInventory = false;
    var openedReports = false;
    var openedRadar = false;

    await tester.pumpWidget(
      wrapCard(
        StoreHealthSummaryCard(
          stats: stats,
          anomaliesOverride: [
            AnomalyAlert(
              severity: AnomalySeverity.warning,
              type: AnomalyType.largeDiscount,
              title: 'خصومات كبيرة',
              detail: 'خصم 30%',
              occurredAt: DateTime(2026, 12, 2),
            ),
          ],
          onOpenInstallments: () => openedInstallments = true,
          onOpenInventory: () => openedInventory = true,
          onOpenReports: () => openedReports = true,
          onOpenRadar: () => openedRadar = true,
        ),
        width: 420,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('يحتاج متابعة'), findsOneWidget);
    expect(find.text('مراجعة الأقساط المتأخرة (1)'), findsOneWidget);
    expect(find.text('نواقص المخزون (3)'), findsOneWidget);
    expect(find.text('تنبيهات الرادار (1)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('health_installments_chip')));
    await tester.tap(find.byKey(const Key('health_inventory_chip')));
    await tester.tap(find.byKey(const Key('health_reports_chip')));
    await tester.tap(find.byKey(const Key('health_radar_chip')));
    await tester.pumpAndSettle();

    expect(openedInstallments, isTrue);
    expect(openedInventory, isTrue);
    expect(openedReports, isTrue);
    expect(openedRadar, isTrue);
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
              type: AnomalyType.shiftDifference,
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

  testWidgets('4. AnomalyRadarCard renders compact single-row card when 0 alerts exist', (tester) async {
    await tester.pumpWidget(
      wrapCard(
        const AnomalyRadarCard(
          anomaliesOverride: [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anomaly_radar_compact_row')), findsOneWidget);
    expect(
      find.text('الرادار الرقابي: الوضع مستقر — لا توجد تنبيهات'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('anomaly_alert_row_0')), findsNothing);
  });

  testWidgets('5. AnomalyRadarCard opens alert detail dialog on row tap and navigates by type', (tester) async {
    AnomalyAlert? navigatedAlert;
    final sampleAlert = AnomalyAlert(
      severity: AnomalySeverity.critical,
      type: AnomalyType.shiftDifference,
      title: 'عجز عند إغلاق وردية',
      detail: 'عجز بمبلغ 150.00 ج.م في وردية #S01',
      occurredAt: DateTime(2026, 12, 3, 10, 30),
    );

    await tester.pumpWidget(
      wrapCard(
        AnomalyRadarCard(
          anomaliesOverride: [sampleAlert],
          onNavigateToType: (alert) => navigatedAlert = alert,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const Key('anomaly_alert_row_0'));
    expect(row, findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();

    // Detail dialog appears with full detail + navigation CTA
    expect(find.text('حرج'), findsOneWidget);
    expect(find.text('عجز بمبلغ 150.00 ج.م في وردية #S01'), findsWidgets);
    final navBtn = find.byKey(const Key('radar_alert_navigate_btn'));
    expect(navBtn, findsOneWidget);

    await tester.tap(navBtn);
    await tester.pumpAndSettle();

    expect(navigatedAlert, sampleAlert);
    expect(find.byKey(const Key('radar_alert_navigate_btn')), findsNothing);
  });
}
