import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/dashboard/data/datasources/dashboard_local_data_source.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAuth implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-scale',
        name: 'مدير الأداء',
        email: 'scale@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'Scale & Performance: 2,000 variants, 1,000 sales, 500 installments -> Dashboard, Arabic Search & Full Excel Export',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-scale',
      );
      final branchId = await bp.getBranchId();
      final now = DateTime.now();

      final seedSw = Stopwatch()..start();
      await db.transaction(() async {
        await db.into(db.categories).insert(
              CategoriesCompanion.insert(
                id: 'cat-scale',
                branchId: branchId,
                name: 'عام',
                createdAt: now,
                updatedAt: now,
              ),
            );

        await db.batch((b) {
          b.insertAll(
            db.customers,
            List.generate(
              500,
              (i) => CustomersCompanion.insert(
                id: 'cust-$i',
                branchId: branchId,
                name: 'عميل تقسيط رقم $i',
                phone: '010${(10000000 + i)}',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          b.insertAll(
            db.products,
            List.generate(
              2000,
              (i) => ProductsCompanion.insert(
                id: 'prod-$i',
                branchId: branchId,
                name: 'تيشيرت قطن موديل $i',
                categoryId: 'cat-scale',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          b.insertAll(
            db.productVariants,
            List.generate(
              2000,
              (i) => ProductVariantsCompanion.insert(
                id: 'var-$i',
                branchId: branchId,
                productId: 'prod-$i',
                sku: 'SKU-SCALE-$i',
                color: 'أسود',
                size: 'L',
                costPrice: 10000,
                sellPrice: 20000,
                quantity: const Value(50),
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          b.insertAll(
            db.sales,
            List.generate(
              1000,
              (i) => SalesCompanion.insert(
                id: 'sale-$i',
                branchId: branchId,
                shortRef: 'INV-S-$i',
                customerId: Value(i < 500 ? 'cust-$i' : null),
                cashierId: 'admin-scale',
                subtotal: 20000,
                discountType: 'none',
                total: 20000,
                paymentMethod: i < 500 ? 'installment' : 'cash',
                date: now,
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          b.insertAll(
            db.saleItems,
            List.generate(
              1000,
              (i) => SaleItemsCompanion.insert(
                id: 'si-$i',
                branchId: branchId,
                saleId: 'sale-$i',
                variantId: 'var-$i',
                productName: 'تيشيرت قطن موديل $i',
                color: 'أسود',
                size: 'L',
                qty: 1,
                priceSnapshot: 20000,
                costSnapshot: 10000,
                lineTotal: 20000,
                createdAt: now,
              ),
            ),
          );

          b.insertAll(
            db.customerInstallments,
            List.generate(
              500,
              (i) => CustomerInstallmentsCompanion.insert(
                id: 'inst-$i',
                branchId: branchId,
                saleId: 'sale-$i',
                customerId: 'cust-$i',
                totalPiasters: 20000,
                downPaymentPiasters: const Value(5000),
                principalPiasters: 15000,
                interestBp: 0,
                monthlyAmountPiasters: 5000,
                remainingPiasters: 15000,
                durationMonths: 3,
                startDate: now,
                endDate: now.add(const Duration(days: 90)),
                createdBy: 'admin-scale',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );
        });
      });
      seedSw.stop();

      // 1. Dashboard stats query
      final dashDs = DashboardLocalDataSourceImpl(db);
      final dashSw = Stopwatch()..start();
      final stats = await dashDs.getDashboardStats();
      dashSw.stop();
      expect(stats.totalInstallmentsOutstanding, 500 * 15000);
      expect(dashSw.elapsedMilliseconds, lessThan(3000));

      // 2. Arabic text search in products/variants & customers
      final searchSw = Stopwatch()..start();
      final matchedProds = await (db.select(db.products)
            ..where((p) => p.name.like('%موديل 199%')))
          .get();
      final matchedCusts = await (db.select(db.customers)
            ..where((c) => c.name.like('%رقم 49%')))
          .get();
      searchSw.stop();
      expect(matchedProds.length, greaterThanOrEqualTo(11)); // 199, 1990..1999
      expect(matchedCusts.length, greaterThanOrEqualTo(11)); // 49, 490..499
      expect(searchSw.elapsedMilliseconds, lessThan(1000));

      // 3. Full Excel Workbook Export
      final excelSvc = ExcelWorkbookService(db, bp, tx);
      final excelSw = Stopwatch()..start();
      final exported = await excelSvc.buildFullWorkbookBytes();
      excelSw.stop();
      expect(exported.bytes.isNotEmpty, isTrue);
      expect(excelSw.elapsedMilliseconds, lessThan(60000));

      // ignore: avoid_print
      print(
        'SCALE_PERF => seed=${seedSw.elapsedMilliseconds}ms, '
        'dashboard=${dashSw.elapsedMilliseconds}ms, '
        'arabicSearch=${searchSw.elapsedMilliseconds}ms, '
        'fullExcel=${excelSw.elapsedMilliseconds}ms (${exported.bytes.length} bytes)',
      );
    },
  );
}
