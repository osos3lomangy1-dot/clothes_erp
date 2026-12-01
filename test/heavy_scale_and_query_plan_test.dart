import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/local_backup_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/dashboard/data/datasources/dashboard_local_data_source.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/invoices/data/datasources/invoices_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/reports/data/datasources/reports_local_data_source.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAuth implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-heavy',
        name: 'مدير الأداء',
        email: 'heavy@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'Heavy Scale (5k variants, 20k sales/items/logs/cash, 3k installments) + WAL Backup + EXPLAIN QUERY PLAN',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_heavy_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}heavy.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA synchronous = NORMAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final dashboardDs = DashboardLocalDataSourceImpl(db);
      final reportsDs = ReportsLocalDataSourceImpl(db);
      final invoicesDs = InvoicesLocalDataSourceImpl(db);
      final backupService = LocalBackupService(
        db,
        gate,
        defaultBackupDirProvider: () async => tempDir,
        liveDbFileProvider: () async => dbFile,
      );

      final branchId = await bp.getBranchId();
      final now = DateTime.now();
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;

      // A) Batch seed 1 full operating year
      final seedSw = Stopwatch()..start();
      await db.transaction(() async {
        await db.into(db.users).insert(
              UsersCompanion.insert(
                id: 'admin-heavy',
                branchId: branchId,
                username: 'admin_heavy',
                passwordHash: 'hash',
                passwordSalt: 'salt',
                role: 'admin',
                displayName: 'مدير الأداء',
                isActive: const Value(true),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await db.into(db.categories).insert(
              CategoriesCompanion.insert(
                id: 'cat_heavy',
                branchId: branchId,
                name: 'ملابس عامة',
                createdAt: now,
                updatedAt: now,
              ),
            );
        await db.into(db.shifts).insert(
              ShiftsCompanion.insert(
                id: 'shift_heavy',
                branchId: branchId,
                cashierId: 'admin-heavy',
                openingBalance: 100000,
                openedAt: now,
                createdAt: now,
                updatedAt: now,
              ),
            );

        await db.batch((batch) {
          // 3,000 Customers
          batch.insertAll(
            db.customers,
            List.generate(
              3000,
              (i) => CustomersCompanion.insert(
                id: 'cust_$i',
                branchId: branchId,
                name: 'عميل ثقيل رقم $i',
                phone: '010${(10000000 + i).toString()}',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          // 5,000 Products + 5,000 ProductVariants
          batch.insertAll(
            db.products,
            List.generate(
              5000,
              (i) => ProductsCompanion.insert(
                id: 'prod_$i',
                branchId: branchId,
                name: 'قميص قطن $i',
                categoryId: 'cat_heavy',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );
          batch.insertAll(
            db.productVariants,
            List.generate(
              5000,
              (i) => ProductVariantsCompanion.insert(
                id: 'var_$i',
                branchId: branchId,
                productId: 'prod_$i',
                sku: 'SKU-HVY-$i',
                size: 'L',
                color: 'أزرق',
                costPrice: 10000,
                sellPrice: 20000,
                quantity: const Value(50),
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          // 20,000 Sales + 20,000 SaleItems spread over 365 days
          batch.insertAll(
            db.sales,
            List.generate(20000, (i) {
              final saleDate = now.subtract(Duration(days: i % 365));
              return SalesCompanion.insert(
                id: 'sale_$i',
                branchId: branchId,
                shortRef: 'INV-$i',
                cashierId: 'admin-heavy',
                shiftId: const Value('shift_heavy'),
                customerId: Value('cust_${i % 3000}'),
                subtotal: 20000,
                discountType: 'none',
                total: 20000,
                paymentMethod: i % 7 == 0 ? 'installment' : 'cash',
                date: saleDate,
                createdAt: saleDate,
                updatedAt: saleDate,
              );
            }),
          );
          batch.insertAll(
            db.saleItems,
            List.generate(20000, (i) {
              final vIdx = i % 5000;
              return SaleItemsCompanion.insert(
                id: 'si_$i',
                branchId: branchId,
                saleId: 'sale_$i',
                variantId: 'var_$vIdx',
                productName: 'قميص قطن $vIdx',
                color: 'أزرق',
                size: 'L',
                qty: 1,
                priceSnapshot: 20000,
                costSnapshot: 10000,
                lineTotal: 20000,
                createdAt: now,
              );
            }),
          );

          // 3,000 CustomerInstallments
          batch.insertAll(
            db.customerInstallments,
            List.generate(3000, (i) {
              final status = i % 5 == 0
                  ? 'overdue'
                  : (i % 4 == 0 ? 'completed' : 'active');
              return CustomerInstallmentsCompanion.insert(
                id: 'inst_$i',
                branchId: branchId,
                saleId: 'sale_${i * 6}',
                customerId: 'cust_$i',
                totalPiasters: 20000,
                principalPiasters: 20000,
                interestBp: 1000,
                monthlyAmountPiasters: 5000,
                remainingPiasters: status == 'completed' ? 0 : 10000,
                durationMonths: 4,
                startDate: now.subtract(Duration(days: i % 180)),
                endDate: now.add(const Duration(days: 120)),
                status: Value(status),
                createdBy: 'admin-heavy',
                createdAt: now,
                updatedAt: now,
              );
            }),
          );

          // 20,000 InventoryLogs
          batch.insertAll(
            db.inventoryLogs,
            List.generate(20000, (i) {
              return InventoryLogsCompanion.insert(
                id: 'log_$i',
                branchId: branchId,
                variantId: 'var_${i % 5000}',
                type: 'sale',
                qtyDelta: -1,
                refType: 'sale',
                refId: Value('sale_$i'),
                userId: 'admin-heavy',
                createdAt: now,
              );
            }),
          );

          // 20,000 CashMovements
          batch.insertAll(
            db.cashMovements,
            List.generate(20000, (i) {
              return CashMovementsCompanion.insert(
                id: 'cm_$i',
                branchId: branchId,
                shiftId: const Value('shift_heavy'),
                type: 'sale',
                method: 'cash',
                direction: 'in',
                amountPiasters: 20000,
                referenceId: Value('sale_$i'),
                createdAt: nowSec - (i % 365) * 86400,
                updatedAt: nowSec,
              );
            }),
          );
        });
      });
      seedSw.stop();

      // B) Measure UI queries & WAL backup
      final dashSw = Stopwatch()..start();
      final dashStats = await dashboardDs.getDashboardStats();
      dashSw.stop();
      expect(dashStats.todayTransactions, greaterThan(0));
      expect(dashSw.elapsedMilliseconds, lessThan(3000));

      final repSw = Stopwatch()..start();
      final salesReport = await reportsDs.getSalesReport(
        startDate: now.subtract(const Duration(days: 30)),
        endDate: now,
      );
      repSw.stop();
      expect(salesReport.totalTransactions, greaterThan(0));
      expect(repSw.elapsedMilliseconds, lessThan(3000));

      final invSearchSw = Stopwatch()..start();
      final invByRef = await invoicesDs.getInvoices(search: 'INV-1999', limit: 50);
      invSearchSw.stop();
      expect(invByRef, isNotEmpty);
      expect(invSearchSw.elapsedMilliseconds, lessThan(3000));

      final invDateSw = Stopwatch()..start();
      final invRecent = await invoicesDs.getInvoices(
        fromDate: now.subtract(const Duration(days: 30)),
        toDate: now,
        limit: 100,
      );
      invDateSw.stop();
      expect(invRecent.length, 100);
      expect(invDateSw.elapsedMilliseconds, lessThan(3000));

      final posSw = Stopwatch()..start();
      final posMatches = await posDs.getVariantsForPos(search: 'قميص قطن 499');
      posSw.stop();
      expect(posMatches, isNotEmpty);
      expect(posSw.elapsedMilliseconds, lessThan(3000));

      final backupSw = Stopwatch()..start();
      await db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
      final backupRes = await backupService.createBackup(
        targetFilePath:
            '${tempDir.path}${Platform.pathSeparator}heavy_backup.sqlite',
      );
      backupSw.stop();
      expect(File(backupRes.filePath).existsSync(), isTrue);
      expect(backupRes.sizeBytes, greaterThan(0));
      expect(backupSw.elapsedMilliseconds, lessThan(5000));

      final integrity = await db.customSelect('PRAGMA integrity_check').get();
      expect(integrity.first.read<String>('integrity_check'), 'ok');

      // ignore: avoid_print
      print(
        'HEAVY_SCALE => seed=${seedSw.elapsedMilliseconds}ms, '
        'dashboard=${dashSw.elapsedMilliseconds}ms, '
        'reports30d=${repSw.elapsedMilliseconds}ms, '
        'invoicesSearch=${invSearchSw.elapsedMilliseconds}ms, '
        'invoicesDate=${invDateSw.elapsedMilliseconds}ms, '
        'posSearch=${posSw.elapsedMilliseconds}ms, '
        'walCheckpoint+vacuumBackup=${backupSw.elapsedMilliseconds}ms (${backupRes.sizeBytes} bytes)',
      );

      // C) EXPLAIN QUERY PLAN on critical queries
      final planQueries = <String, String>{
        'sales_by_created_at':
            'EXPLAIN QUERY PLAN SELECT * FROM sales WHERE deleted_at IS NULL AND created_at >= 0 ORDER BY created_at DESC LIMIT 100',
        'sales_by_short_ref':
            "EXPLAIN QUERY PLAN SELECT * FROM sales WHERE short_ref = 'INV-1999'",
        'sale_items_by_sale_id':
            "EXPLAIN QUERY PLAN SELECT * FROM sale_items WHERE sale_id = 'sale_1999'",
        'installments_by_status':
            "EXPLAIN QUERY PLAN SELECT * FROM customer_installments WHERE deleted_at IS NULL AND status = 'overdue'",
        'installments_by_customer_id':
            "EXPLAIN QUERY PLAN SELECT * FROM customer_installments WHERE deleted_at IS NULL AND customer_id = 'cust_10'",
        'inventory_logs_by_variant_id':
            "EXPLAIN QUERY PLAN SELECT * FROM inventory_logs WHERE variant_id = 'var_10'",
        'cash_movements_by_shift_id':
            "EXPLAIN QUERY PLAN SELECT * FROM cash_movements WHERE deleted_at IS NULL AND shift_id = 'shift_heavy'",
      };

      for (final entry in planQueries.entries) {
        final rows = await db.customSelect(entry.value).get();
        final details = rows.map((r) => r.read<String>('detail')).toList();
        final hasFullScan = details.any(
          (d) => d.toUpperCase().contains('SCAN ') && !d.toUpperCase().contains('USING INDEX'),
        );
        // ignore: avoid_print
        print(
          'QUERY_PLAN[${entry.key}]${hasFullScan ? " [SCAN_WARNING]" : " [INDEXED]"} => ${details.join(" | ")}',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
