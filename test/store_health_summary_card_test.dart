import 'package:clothes_erp/core/constants/app_colors.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:clothes_erp/features/dashboard/domain/entities/dashboard_stats_entity.dart';
import 'package:clothes_erp/features/dashboard/presentation/widgets/anomaly_radar_card.dart';
import 'package:clothes_erp/features/dashboard/presentation/widgets/store_health_summary_card.dart';
import 'package:clothes_erp/features/inventory/presentation/cubits/inventory_cubit.dart';
import 'package:clothes_erp/features/inventory/presentation/cubits/inventory_state.dart';
import 'package:clothes_erp/features/inventory/presentation/screens/inventory_screen.dart';
import 'package:clothes_erp/features/product_variants/domain/entities/variant_entity.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

class _FakeInventoryCubit extends Cubit<InventoryState>
    implements InventoryCubit {
  _FakeInventoryCubit(List<VariantEntity> items) : super(InventoryLoaded(items));

  @override
  Future<void> loadInventory({bool lowStockOnly = false}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final sl = GetIt.instance;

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

  tearDown(() async {
    await sl.reset();
  });

  testWidgets(
    '1. StoreHealthSummaryCard renders compact 2-color header badge without duplicate KPI boxes (0 overflows)',
    (tester) async {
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

      expect(find.text('صحة المتجر: مستقر'), findsOneWidget);
      expect(find.byKey(const Key('health_radar_chip')), findsNothing);
      expect(find.byKey(const Key('health_installments_chip')), findsNothing);

      final cardContainer = tester.widget<Container>(
        find.byKey(const Key('store_health_summary_card')),
      );
      final deco = cardContainer.decoration! as BoxDecoration;
      expect(deco.color, AppColors.surfaceContainerLowest);
      expect(
        (deco.border! as Border).top.color,
        AppColors.outlineVariant,
      );
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    '2. StoreHealthSummaryCard renders attention badge with small dot when low stock or overdue exists',
    (tester) async {
      const stats = DashboardStatsEntity(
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
                type: AnomalyType.largeDiscount,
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

      expect(find.text('صحة المتجر: يحتاج متابعة'), findsOneWidget);
      expect(find.byKey(const Key('health_attention_dot')), findsOneWidget);
    },
  );

  testWidgets('3. StoreHealthSummaryCard renders critical badge with critical dot only', (tester) async {
    const stats = DashboardStatsEntity(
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

    expect(find.text('صحة المتجر: تنبيهات هامة'), findsOneWidget);
    expect(find.byKey(const Key('health_critical_dot')), findsOneWidget);
  });

  testWidgets('4. AnomalyRadarCard renders compact header badge at 0 alerts and opens clean status dialog on tap', (tester) async {
    await tester.pumpWidget(
      wrapCard(
        const AnomalyRadarCard(
          anomaliesOverride: [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anomaly_radar_compact_row')), findsOneWidget);
    expect(find.text('رادار: سليم'), findsOneWidget);
    expect(find.byKey(const Key('anomaly_radar_refresh_btn')), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);

    await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anomaly_radar_dialog')), findsOneWidget);
    expect(
      find.text('الرادار الرقابي: الوضع مستقر — لا توجد تنبيهات خلال آخر 30 يوماً.'),
      findsOneWidget,
    );
  });

  testWidgets('5. AnomalyRadarCard header badge shows count, opens radar dialog, and routes by type', (tester) async {
    AnomalyAlert? navigatedAlert;
    final sampleAlert = AnomalyAlert(
      severity: AnomalySeverity.critical,
      type: AnomalyType.shiftDifference,
      title: 'عجز عند إغلاق وردية',
      detail: 'عجز بمبلغ 150.00 ج.م في وردية #S01',
      occurredAt: DateTime(2026, 12, 3, 10, 30),
      items: [
        AnomalyEvidenceItem(
          title: 'وردية #S01 — كريم',
          subtitle: 'عجز بمبلغ 150.00 ج.م',
          occurredAt: DateTime(2026, 12, 3, 10, 30),
          targetId: 'S01',
        ),
      ],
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

    expect(find.text('رادار المراقبة (1)'), findsOneWidget);
    expect(find.byKey(const Key('anomaly_radar_dot')), findsOneWidget);

    await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('anomaly_radar_dialog')), findsOneWidget);
    expect(find.byKey(const Key('anomaly_alert_row_0')), findsOneWidget);
    expect(find.text('وردية #S01 — كريم'), findsOneWidget);

    final navBtn = find.byKey(const Key('radar_alert_navigate_btn_0'));
    expect(navBtn, findsOneWidget);

    await tester.tap(navBtn);
    await tester.pumpAndSettle();

    expect(navigatedAlert, sampleAlert);
    expect(find.byKey(const Key('anomaly_radar_dialog')), findsNothing);
  });

  testWidgets('6. Header badges auto-refresh on DB updates without reload button', (tester) async {
    await sl.reset();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      await sl.reset();
    });
    sl.registerSingleton<AppDatabase>(db);
    sl.registerSingleton<AnomalyRadarService>(AnomalyRadarService(db));

    const stats = DashboardStatsEntity();
    await tester.pumpWidget(
      wrapCard(
        const Row(
          children: [
            StoreHealthSummaryCard(stats: stats),
            SizedBox(width: 8),
            AnomalyRadarCard(),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('رادار: سليم'), findsOneWidget);
    expect(find.text('صحة المتجر: مستقر'), findsOneWidget);

    final now = DateTime.now();
    await tester.runAsync(() async {
      await db.into(db.users).insert(
            UsersCompanion.insert(
              id: 'u_radar',
              branchId: 'b_default',
              username: 'radar_admin',
              displayName: 'مدير',
              passwordHash: 'h',
              passwordSalt: 's',
              role: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.shifts).insert(
            ShiftsCompanion.insert(
              id: 'sh_short_1',
              branchId: 'b_default',
              cashierId: 'u_radar',
              openingBalance: 10000,
              openedAt: now.subtract(const Duration(hours: 2)),
              closedAt: Value(now),
              expectedBalance: const Value(50000),
              countedBalance: const Value(35000),
              difference: const Value(-15000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });

    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();

    expect(find.text('رادار المراقبة (1)'), findsOneWidget);
    expect(find.text('صحة المتجر: تنبيهات هامة'), findsOneWidget);
  });

  testWidgets('7. InventoryScreen(initialLowStockOnly: true) pre-filters directly to low stock items', (tester) async {
    await sl.reset();
    final now = DateTime(2026, 12, 1);
    final items = [
      VariantEntity(
        id: 'v_ok',
        productId: 'p1',
        productName: 'تيشيرت متوفر',
        productCode: 'TS01',
        size: 'L',
        color: 'أسود',
        quantity: 25,
        minStock: 5,
        costPrice: 10000,
        salePrice: 20000,
        createdAt: now,
      ),
      VariantEntity(
        id: 'v_low',
        productId: 'p2',
        productName: 'بنطلون منخفض',
        productCode: 'PT02',
        size: 'M',
        color: 'كحلي',
        quantity: 2,
        minStock: 5,
        costPrice: 15000,
        salePrice: 30000,
        createdAt: now,
      ),
    ];
    sl.registerFactory<InventoryCubit>(() => _FakeInventoryCubit(items));

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: InventoryScreen(initialLowStockOnly: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('بنطلون منخفض'), findsWidgets);
    expect(find.textContaining('تيشيرت متوفر'), findsNothing);
  });

  testWidgets('8. AnomalyRadarCard dialog lists alert.items with staff/customer and opens contract directly on waiver tap', (tester) async {
    String? openedContractId;
    final waiverAlert = AnomalyAlert(
      severity: AnomalySeverity.info,
      type: AnomalyType.installmentWaiver,
      title: 'خصومات سماح / إعفاء أقساط',
      detail: 'تم تسجيل 1 عملية سماح/إعفاء على عقود سارية خلال آخر 30 يوماً',
      occurredAt: DateTime(2026, 12, 3),
      items: [
        AnomalyEvidenceItem(
          title: 'أحمد محمود',
          subtitle: 'قيمة السماح: 50.00 ج.م · الموظف: طارق · عقد #INST99',
          occurredAt: DateTime(2026, 12, 3),
          targetId: 'inst_contract_99',
        ),
      ],
    );

    await tester.pumpWidget(
      wrapCard(
        AnomalyRadarCard(
          anomaliesOverride: [waiverAlert],
          onOpenInstallmentContract: (id) => openedContractId = id,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
    await tester.pumpAndSettle();

    expect(find.text('أحمد محمود'), findsOneWidget);
    expect(
      find.text('قيمة السماح: 50.00 ج.م · الموظف: طارق · عقد #INST99'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('radar_evidence_item_0_0')));
    await tester.pumpAndSettle();

    expect(openedContractId, 'inst_contract_99');
  });
}
