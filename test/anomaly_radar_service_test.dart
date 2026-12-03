import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubDisabledFeatureGate implements FeatureGate {
  final Map<String, bool> _map;
  _StubDisabledFeatureGate(this._map);

  @override
  Future<Map<String, bool>> getFeatures() async => _map;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late AnomalyRadarService radar;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    radar = AnomalyRadarService(db);
  });

  tearDown(() async => db.close());

  test('clean database returns empty anomaly list', () async {
    final alerts = await radar.scanRecentAnomalies(
      days: 30,
      now: DateTime(2026, 12, 2),
    );
    expect(alerts, isEmpty);
  });

  test(
    'detects shift shortage, negative inventory adjustment, large discount >= 25%, high returns > 15%, and installment waiver audit log',
    () async {
      final now = DateTime(2026, 12, 2, 12, 0);

      await db.into(db.users).insert(
            UsersCompanion.insert(
              id: 'u1',
              branchId: 'b1',
              username: 'cashier1',
              displayName: 'كريم محمد',
              passwordHash: 'h',
              passwordSalt: 's',
              role: 'cashier',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_w1',
              branchId: 'b1',
              name: 'أحمد علي',
              phone: '01012345678',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_1',
              branchId: 'b1',
              name: 'جواكت',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_1',
              branchId: 'b1',
              name: 'جاكيت شتوي',
              categoryId: 'cat_1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var1',
              branchId: 'b1',
              productId: 'prod_1',
              sku: 'JKT-01',
              color: 'أسود',
              size: 'L',
              costPrice: 10000,
              sellPrice: 20000,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale_inst_1',
              branchId: 'b1',
              shortRef: 'INST01',
              cashierId: 'u1',
              customerId: const Value('cust_w1'),
              subtotal: 30000,
              discountType: 'none',
              total: 30000,
              paymentMethod: 'installment',
              date: now.subtract(const Duration(days: 10)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst_1',
              branchId: 'b1',
              saleId: 'sale_inst_1',
              customerId: 'cust_w1',
              totalPiasters: 30000,
              principalPiasters: 30000,
              interestBp: 0,
              monthlyAmountPiasters: 10000,
              remainingPiasters: 25000,
              durationMonths: 3,
              startDate: now.subtract(const Duration(days: 10)),
              endDate: now.add(const Duration(days: 80)),
              createdBy: 'u1',
              createdAt: now.subtract(const Duration(days: 10)),
              updatedAt: now.subtract(const Duration(days: 10)),
            ),
          );
      // Completed/closed contract whose waiver should be EXCLUDED
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst_closed',
              branchId: 'b1',
              saleId: 'sale_inst_1',
              customerId: 'cust_w1',
              totalPiasters: 30000,
              principalPiasters: 30000,
              interestBp: 0,
              monthlyAmountPiasters: 10000,
              remainingPiasters: 0,
              durationMonths: 3,
              startDate: now.subtract(const Duration(days: 10)),
              endDate: now.add(const Duration(days: 80)),
              status: const Value('completed'),
              createdBy: 'u1',
              createdAt: now.subtract(const Duration(days: 10)),
              updatedAt: now,
            ),
          );
      // Active contract with initial-creation waiver (< 5 min from createdAt) -> EXCLUDED
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst_init',
              branchId: 'b1',
              saleId: 'sale_inst_1',
              customerId: 'cust_w1',
              totalPiasters: 30000,
              principalPiasters: 30000,
              interestBp: 0,
              monthlyAmountPiasters: 10000,
              remainingPiasters: 28000,
              durationMonths: 3,
              startDate: now.subtract(const Duration(days: 3)),
              endDate: now.add(const Duration(days: 87)),
              createdBy: 'u1',
              createdAt: now.subtract(const Duration(days: 3)),
              updatedAt: now.subtract(const Duration(days: 3)),
            ),
          );

      // 1. Shift with shortage of -150.00 EGP (-15000 piasters)
      await db.into(db.shifts).insert(
            ShiftsCompanion.insert(
              id: 'sh_short_01',
              branchId: 'b1',
              cashierId: 'u1',
              openingBalance: 10000,
              openedAt: now.subtract(const Duration(hours: 8)),
              closedAt: Value(now.subtract(const Duration(hours: 1))),
              expectedBalance: const Value(50000),
              countedBalance: const Value(35000),
              difference: const Value(-15000),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 2. Negative inventory adjustment (-6 units)
      await db.into(db.inventoryLogs).insert(
            InventoryLogsCompanion.insert(
              id: 'log_adj_1',
              branchId: 'b1',
              variantId: 'var1',
              type: 'adjustment',
              qtyDelta: -6,
              refType: 'manual_adjustment',
              userId: 'u1',
              createdAt: now.subtract(const Duration(days: 2)),
            ),
          );

      // 3. Sale with large discount (30% = 30000 out of 100000) -> total 70000
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale_disc_1',
              branchId: 'b1',
              shortRef: 'DISC01',
              cashierId: 'u1',
              subtotal: 100000,
              discountType: 'fixed',
              discountValue: const Value(30000),
              discountAmount: const Value(30000),
              total: 70000,
              paymentMethod: 'cash',
              date: now.subtract(const Duration(days: 3)),
              createdAt: now.subtract(const Duration(days: 3)),
              updatedAt: now.subtract(const Duration(days: 3)),
            ),
          );

      // 4. Return of 20000 out of 70000 sales (~28.6% > 15%)
      await db.into(db.returns).insert(
            ReturnsCompanion.insert(
              id: 'ret_high_1',
              branchId: 'b1',
              saleId: const Value('sale_disc_1'),
              cashierId: 'u1',
              reason: 'مرتجع اختبار',
              refundAmount: 20000,
              paymentMethod: 'cash',
              date: now.subtract(const Duration(days: 1)),
              createdAt: now.subtract(const Duration(days: 1)),
              updatedAt: now.subtract(const Duration(days: 1)),
            ),
          );

      // 5. Installment waivers in audit_logs (active mid-contract vs excluded closed & initial waivers)
      await db.into(db.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud_waiver_1',
              branchId: 'b1',
              userId: 'u1',
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst_1',
              oldValue: const Value('30000'),
              newValue: const Value('25000'),
              createdAt: now.subtract(const Duration(days: 1)),
            ),
          );
      await db.into(db.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud_waiver_closed',
              branchId: 'b1',
              userId: 'u1',
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst_closed',
              oldValue: const Value('10000'),
              newValue: const Value('0'),
              createdAt: now.subtract(const Duration(days: 1)),
            ),
          );
      await db.into(db.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud_waiver_init',
              branchId: 'b1',
              userId: 'u1',
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst_init',
              oldValue: const Value('30000'),
              newValue: const Value('28000'),
              createdAt: now.subtract(const Duration(days: 3)).add(
                const Duration(minutes: 2),
              ),
            ),
          );

      final alerts = await radar.scanRecentAnomalies(days: 30, now: now);
      expect(alerts.length, 5);

      expect(
        alerts.any(
          (a) =>
              a.severity == AnomalySeverity.critical &&
              a.title.contains('عجز') &&
              a.detail.contains('150.00'),
        ),
        isTrue,
      );
      expect(
        alerts.any(
          (a) =>
              a.title.contains('تسويات مخزون بالنقص') &&
              a.detail.contains('6 قطعة'),
        ),
        isTrue,
      );
      expect(
        alerts.any(
          (a) =>
              a.severity == AnomalySeverity.critical &&
              a.title.contains('نسبة مرتجعات مرتفعة') &&
              a.detail.contains('200.00'),
        ),
        isTrue,
      );
      expect(
        alerts.any(
          (a) =>
              a.title.contains('خصومات كبيرة') &&
              a.detail.contains('300.00'),
        ),
        isTrue,
      );
      final waiverAlert =
          alerts.firstWhere((a) => a.type == AnomalyType.installmentWaiver);
      expect(waiverAlert.severity, AnomalySeverity.info);
      expect(waiverAlert.items.length, 1);
      expect(waiverAlert.items.first.title, 'أحمد علي');
      expect(waiverAlert.items.first.subtitle, contains('50.00'));
      expect(waiverAlert.items.first.subtitle, contains('كريم محمد'));
      expect(waiverAlert.items.first.targetId, 'inst_1');
      final shiftAlert = alerts.firstWhere((a) => a.type == AnomalyType.shiftDifference);
      expect(shiftAlert.items.first.title, contains('كريم محمد'));
      final adjAlert = alerts.firstWhere((a) => a.type == AnomalyType.inventoryAdjustment);
      expect(adjAlert.items.first.title, contains('جاكيت شتوي'));
      final discAlert = alerts.firstWhere((a) => a.type == AnomalyType.largeDiscount);
      expect(discAlert.items.first.title, contains('DISC01'));
      final retAlert = alerts.firstWhere((a) => a.type == AnomalyType.returnsAnomaly);
      expect(retAlert.items.first.title, contains('DISC01'));
    },
  );

  test(
    'suppresses installmentWaiver, shiftDifference, and inventoryAdjustment when disabled in FeatureGate',
    () async {
      final now = DateTime(2026, 12, 2, 12, 0);

      await getIt.reset();
      getIt.registerSingleton<FeatureGate>(
        _StubDisabledFeatureGate({
          FeatureKeys.installments: false,
          FeatureKeys.shifts: false,
          FeatureKeys.inventoryLogs: false,
        }),
      );
      addTearDown(getIt.reset);

      await db.into(db.users).insert(
            UsersCompanion.insert(
              id: 'u1',
              branchId: 'b1',
              username: 'cashier1',
              displayName: 'كريم محمد',
              passwordHash: 'h',
              passwordSalt: 's',
              role: 'cashier',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'c1',
              branchId: 'b1',
              name: 'أحمد علي',
              phone: '01000000001',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.shifts).insert(
            ShiftsCompanion.insert(
              id: 'shift_closed_short',
              branchId: 'b1',
              cashierId: 'u1',
              openingBalance: 10000,
              openedAt: now.subtract(const Duration(hours: 8)),
              closedAt: Value(now.subtract(const Duration(hours: 1))),
              difference: const Value(-15000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.inventoryLogs).insert(
            InventoryLogsCompanion.insert(
              id: 'log_1',
              branchId: 'b1',
              variantId: 'v1',
              qtyDelta: -5,
              type: 'adjustment',
              refId: const Value('adj_1'),
              refType: 'manual_adjustment',
              userId: 'u1',
              createdAt: now.subtract(const Duration(hours: 2)),
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 's_inst_1',
              branchId: 'b1',
              shortRef: 'INV01',
              cashierId: 'u1',
              customerId: const Value('c1'),
              date: now.subtract(const Duration(days: 5)),
              subtotal: 100000,
              discountType: 'none',
              total: 100000,
              paymentMethod: 'installment',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst_1',
              branchId: 'b1',
              customerId: 'c1',
              saleId: 's_inst_1',
              planId: const Value('p1'),
              totalPiasters: 100000,
              principalPiasters: 100000,
              interestBp: 0,
              remainingPiasters: 50000,
              durationMonths: 5,
              monthlyAmountPiasters: 20000,
              startDate: now.subtract(const Duration(days: 5)),
              endDate: now.add(const Duration(days: 150)),
              createdBy: 'u1',
              createdAt: now.subtract(const Duration(days: 5)),
              updatedAt: now.subtract(const Duration(days: 5)),
            ),
          );
      await db.into(db.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud_waiver_1',
              branchId: 'b1',
              userId: 'u1',
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst_1',
              oldValue: const Value('55000'),
              newValue: const Value('50000'),
              createdAt: now.subtract(const Duration(hours: 1)),
            ),
          );

      final alerts = await radar.scanRecentAnomalies(days: 30, now: now);
      expect(alerts.any((a) => a.type == AnomalyType.installmentWaiver), isFalse);
      expect(alerts.any((a) => a.type == AnomalyType.shiftDifference), isFalse);
      expect(alerts.any((a) => a.type == AnomalyType.inventoryAdjustment), isFalse);
    },
  );
}

