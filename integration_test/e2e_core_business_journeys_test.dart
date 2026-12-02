import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/services/local_backup_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

class _InMemoryAuthLocalDataSource implements AuthLocalDataSource {
  UserModel? _user;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;
  late AppDatabase testDb;

  setUp(() async {
    await getIt.reset();
    await configureDependencies();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AuthLocalDataSource>(_InMemoryAuthLocalDataSource());
    tempDir = await Directory.systemTemp.createTemp('bay3ah_e2e_journeys_');
    dbFile = File('${tempDir.path}${Platform.pathSeparator}e2e.sqlite');
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    final auth = getIt<AuthLocalDataSource>();
    await auth.cacheUser(
      UserModel(
        id: 'admin-e2e',
        name: 'مدير الاختبار',
        email: 'admin@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      ),
    );
  });

  tearDown(() async {
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'Journey 1: Shift open -> POS cash sale with idempotency -> close shift Z-Report',
    (tester) async {
      final now = DateTime.now();
      await testDb.into(testDb.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-e2e',
              branchId: 'default',
              name: 'ملابس',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.products).insert(
            ProductsCompanion.insert(
              id: 'prod-e2e',
              branchId: 'default',
              name: 'تيشيرت قطن',
              categoryId: 'cat-e2e',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-e2e',
              branchId: 'default',
              productId: 'prod-e2e',
              sku: 'SKU-E2E-1',
              color: 'أسود',
              size: 'L',
              costPrice: 20000,
              sellPrice: 50000,
              quantity: const Value(10),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final shiftDs = getIt<ShiftLocalDataSource>();
      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 100000, // 1,000 EGP
        cashierId: 'admin-e2e',
        cashierName: 'مدير الاختبار',
      );

      final posDs = getIt<PosLocalDataSource>();
      final saleId = await posDs.checkout(
        items: [
          {
            'variantId': 'var-e2e',
            'name': 'تيشيرت قطن',
            'color': 'أسود',
            'size': 'L',
            'qty': 2,
            'price': 50000,
            'cost': 20000,
          },
        ],
        total: 100000,
        cashierId: 'admin-e2e',
        shiftId: shift.id,
        paymentMethod: 'cash',
        operationId: 'e2e-op-1',
        cartHash: 'e2e-hash-1',
      );
      // Duplicate operationId must be idempotent (return same saleId, no double deduction)
      final dupSaleId = await posDs.checkout(
        items: [
          {
            'variantId': 'var-e2e',
            'name': 'تيشيرت قطن',
            'color': 'أسود',
            'size': 'L',
            'qty': 2,
            'price': 50000,
            'cost': 20000,
          },
        ],
        total: 100000,
        cashierId: 'admin-e2e',
        shiftId: shift.id,
        paymentMethod: 'cash',
        operationId: 'e2e-op-1',
        cartHash: 'e2e-hash-1',
      );
      expect(dupSaleId, saleId);

      final variantAfter = await (testDb.select(testDb.productVariants)
            ..where((v) => v.id.equals('var-e2e')))
          .getSingle();
      expect(variantAfter.quantity, 8);

      final summary = await shiftDs.getShiftSummary(shift.id);
      expect(summary.cashSales, 100000);
      expect(summary.expectedCashInDrawer, 200000);

      final closed = await shiftDs.closeShift(
        countedBalance: 200000,
        shiftId: shift.id,
        userId: 'admin-e2e',
      );
      expect(closed.difference, 0);
    },
  );

  testWidgets(
    'Journey 2: Installments lifecycle (firstDueDate + waiver + reschedule + mergeRemainderIntoLast)',
    (tester) async {
      final gate = getIt<FeatureGate>();
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-e2e',
      );
      final pinService = getIt<ManagerPinService>();
      await pinService.setPin(pin: '1234', userId: 'admin-e2e');

      final now = DateTime.now();
      await testDb.into(testDb.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-e2e',
              branchId: 'default',
              name: 'عميل تقسيط E2E',
              phone: '01012345678',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.sales).insert(
            SalesCompanion.insert(
              id: 'sale-inst-e2e',
              branchId: 'default',
              shortRef: 'INV-E2E-2',
              cashierId: 'admin-e2e',
              subtotal: 120000,
              discountType: 'none',
              total: 120000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );

      final facade = getIt<InstallmentsFacade>();
      final firstDue = DateTime(now.year, now.month, 10).add(
        const Duration(days: 30),
      );
      final createRes = await facade.createContract(
        saleId: 'sale-inst-e2e',
        customerId: 'cust-e2e',
        totalPiasters: 120000,
        downPaymentPiasters: 20000,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 5,
        startDate: now,
        firstDueDate: firstDue,
        pin: '1234',
      );
      expect(createRes.isRight(), isTrue);
      final contract = createRes.getOrElse(() => throw Exception());
      expect(contract.remainingPiasters, 100000);

      // Apply 20,000 waiver discount (must pass CHECK constraint & keep cash_movements clean)
      final cashBefore = (await testDb.select(testDb.cashMovements).get()).length;
      final waiveRes = await facade.applyWaiverDiscount(
        contractId: contract.id,
        waiverPiasters: 20000,
        reason: 'سماح E2E',
        pin: '1234',
      );
      expect(waiveRes.isRight(), isTrue);
      expect(waiveRes.getOrElse(() => throw Exception()).remainingPiasters, 80000);
      final cashAfter = (await testDb.select(testDb.cashMovements).get()).length;
      expect(cashAfter, cashBefore);

      // Partial payment on installment 2 (5,000 of 20,000) then mergeRemainderIntoLast
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 5000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      final deferRes = await facade.deferInstallment(
        contractId: contract.id,
        installmentNumber: 2,
        mode: InstallmentDeferralMode.mergeRemainderIntoLast,
        reason: 'ترحيل المتبقي للأخير',
        pin: '1234',
      );
      expect(deferRes.isRight(), isTrue);
    },
  );

  testWidgets(
    'Journey 3: Excel template round-trip + duplicate guard + local backup & restore integrity',
    (tester) async {
      final excelSvc = ExcelWorkbookService(
        testDb,
        getIt<BranchProvider>(),
        getIt<TxWriter>(),
      );
      final templateBytes = excelSvc.buildMigrationTemplateBytes();
      final preview = await excelSvc.analyzeMultiSheetWorkbook(templateBytes);
      expect(preview.errorCount, 0);

      final importRes = await excelSvc.executeWorkbookImport(
        preview: preview,
        userId: 'admin-e2e',
      );
      expect(importRes.installmentsAdded, greaterThan(0));

      // Re-importing the exact same template must warn & skip duplicate contractId
      final rePreview = await excelSvc.analyzeMultiSheetWorkbook(templateBytes);
      expect(rePreview.warningCount, greaterThan(0));
      final reImportRes = await excelSvc.executeWorkbookImport(
        preview: rePreview,
        userId: 'admin-e2e',
      );
      expect(reImportRes.installmentsAdded, 0);

      // Backup & Restore + PRAGMA integrity_check
      final backupDir = Directory('${tempDir.path}${Platform.pathSeparator}backups');
      await backupDir.create();
      final backupSvc = LocalBackupService(
        testDb,
        getIt<FeatureGate>(),
        defaultBackupDirProvider: () async => backupDir,
        liveDbFileProvider: () async => dbFile,
      );
      final snap = await backupSvc.createBackup(userId: 'admin-e2e');
      await backupSvc.restoreFromBackup(
        sourceBackupPath: snap.filePath,
        userId: 'admin-e2e',
      );

      final raw = sqlite.sqlite3.open(dbFile.path, mode: sqlite.OpenMode.readOnly);
      try {
        final integrity = raw.select('PRAGMA integrity_check;');
        expect(integrity.first.values.first, 'ok');
      } finally {
        raw.dispose();
      }
    },
  );
}
