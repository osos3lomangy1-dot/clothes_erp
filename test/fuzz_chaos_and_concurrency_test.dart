import 'dart:io';
import 'dart:math';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/services/local_backup_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/returns/data/datasources/returns_local_data_source.dart';
import 'package:clothes_erp/features/returns/domain/entities/return_item_entity.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAuth implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-fuzz',
        name: 'مدير الاختبار',
        email: 'fuzz@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

int _expectedTotalInterest({
  required int financedPrincipal,
  required int durationMonths,
  required InstallmentInterestModel interestModel,
  required int interestValue,
  required int intervalDays,
}) {
  switch (interestModel) {
    case InstallmentInterestModel.fixed:
      return interestValue;
    case InstallmentInterestModel.percentTotal:
      return (financedPrincipal * interestValue) ~/ 10000;
    case InstallmentInterestModel.percentMonthly:
      if (intervalDays > 0) {
        return ((financedPrincipal *
                    interestValue *
                    durationMonths *
                    intervalDays) +
                150000) ~/
            300000;
      }
      return (financedPrincipal * interestValue * durationMonths) ~/ 10000;
  }
}

void main() {
  group('A) Fuzz & Property-Based Tests (500+ cases)', () {
    test('300 random & edge-case installment contracts preserve piaster invariants', () {
      final rng = Random(42);
      final edgeDates = [
        DateTime(2024, 2, 29), // leap day
        DateTime(2025, 1, 31), // month-end rollover
        DateTime(2025, 12, 31),
        DateTime(2026, 3, 30),
      ];
      const intervals = [0, 7, 15, 30];
      const models = InstallmentInterestModel.values;

      for (var i = 0; i < 300; i++) {
        final totalPiasters = i == 0
            ? 1
            : (rng.nextInt(5000000) + 1) | (rng.nextBool() ? 1 : 0);
        final downPaymentPiasters = i % 10 == 0
            ? 0
            : (i % 10 == 1
                  ? totalPiasters
                  : rng.nextInt(totalPiasters + 1));
        final durationMonths = i % 15 == 0
            ? 1
            : (i % 15 == 1 ? 120 : rng.nextInt(120) + 1);
        final intervalDays = intervals[rng.nextInt(intervals.length)];
        final model = models[rng.nextInt(models.length)];
        final interestValue = model == InstallmentInterestModel.fixed
            ? rng.nextInt(200000)
            : rng.nextInt(10001); // 0%..100% in basis points
        final startDate = i < edgeDates.length
            ? edgeDates[i]
            : edgeDates[rng.nextInt(edgeDates.length)].add(
                Duration(days: rng.nextInt(400)),
              );

        final scheduleRes = InstallmentCalculator.calculateSchedule(
          principalPiasters: totalPiasters,
          durationMonths: durationMonths,
          interestModel: model,
          interestValue: interestValue,
          downPaymentPiasters: downPaymentPiasters,
          startDate: startDate,
          intervalDays: intervalDays,
        );

        expect(
          scheduleRes.isRight(),
          isTrue,
          reason: 'Case $i failed unexpectedly: $scheduleRes',
        );

        final entries = scheduleRes.getOrElse(() => const []);
        expect(entries.length, durationMonths);

        final financedPrincipal = totalPiasters - downPaymentPiasters;
        final expectedInterest = _expectedTotalInterest(
          financedPrincipal: financedPrincipal,
          durationMonths: durationMonths,
          interestModel: model,
          interestValue: interestValue,
          intervalDays: intervalDays,
        );

        final sumAmount = entries.fold<int>(0, (s, e) => s + e.amountPiasters);
        final sumPrincipal = entries.fold<int>(
          0,
          (s, e) => s + e.principalComponentPiasters,
        );
        final sumInterest = entries.fold<int>(
          0,
          (s, e) => s + e.interestComponentPiasters,
        );

        expect(
          sumPrincipal,
          financedPrincipal,
          reason: 'Principal mismatch at case $i',
        );
        expect(
          sumInterest,
          expectedInterest,
          reason: 'Interest mismatch at case $i',
        );
        expect(
          sumAmount,
          financedPrincipal + expectedInterest,
          reason: 'Total schedule mismatch at case $i',
        );

        // Generate random partial/multiple payments + verify allocation
        final paymentCount = rng.nextInt(6);
        final payments = <InstallmentPaymentEntity>[];
        var totalPaid = 0;
        for (var p = 0; p < paymentCount; p++) {
          final maxRemaining = (sumAmount - totalPaid).clamp(0, sumAmount);
          if (maxRemaining == 0) break;
          final payAmount = p == paymentCount - 1 && rng.nextBool()
              ? maxRemaining
              : rng.nextInt(maxRemaining) + 1;
          totalPaid += payAmount;
          payments.add(
            InstallmentPaymentEntity(
              id: 'pay_${i}_$p',
              branchId: 'branch_main',
              customerInstallmentId: 'contract_$i',
              amountPiasters: payAmount,
              paymentMethod: 'cash',
              paidAt: startDate.add(Duration(days: p * 10 + 1)),
              receiptNumber: 'RCPT-$i-$p',
              recordedBy: 'admin-fuzz',
              createdAt: startDate,
              updatedAt: startDate,
            ),
          );
        }

        final allocations = InstallmentCalculator.allocatePaymentsToSchedule(
          schedule: entries,
          payments: payments,
        );
        expect(allocations.length, entries.length);

        var allocatedSum = 0;
        for (final alloc in allocations) {
          final entryPaid =
              alloc.paidRegularPiasters + alloc.paidFromExcessPiasters;
          expect(entryPaid, greaterThanOrEqualTo(0));
          expect(entryPaid, lessThanOrEqualTo(alloc.entry.amountPiasters));
          expect(
            alloc.entry.amountPiasters - entryPaid,
            greaterThanOrEqualTo(0),
          );
          allocatedSum += entryPaid;
        }
        expect(allocatedSum, totalPaid);

        final remaining = sumAmount - allocatedSum;
        expect(remaining, greaterThanOrEqualTo(0));

        // Early settlement / waiver fuzz check
        final settleDate = startDate.add(Duration(days: rng.nextInt(400)));
        final mode = EarlySettlementMode
            .values[rng.nextInt(EarlySettlementMode.values.length)];
        final settlement = InstallmentCalculator.calculateEarlySettlement(
          financedPrincipalPiasters: financedPrincipal,
          totalContractInterestPiasters: expectedInterest,
          paidTowardsSchedulePiasters: allocatedSum,
          currentRemainingPiasters: remaining,
          durationMonths: durationMonths,
          startDate: startDate,
          settlementDate: settleDate,
          mode: mode,
          customWaiverPiasters: rng.nextInt(remaining + 5000),
        );
        expect(settlement.settlementAmountPiasters, greaterThanOrEqualTo(0));
        expect(settlement.waivedInterestPiasters, greaterThanOrEqualTo(0));
        expect(
          settlement.settlementAmountPiasters +
              settlement.waivedInterestPiasters,
          remaining,
        );
      }
    });

    test('200 malformed/fuzzed Excel inputs never crash analyzeMultiSheetWorkbook', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final service = ExcelWorkbookService(db, bp, tx);

      final rng = Random(42);
      const garbageValues = <dynamic>[
        '١٢٣٤٥', // Arabic-Indic numerals
        '٩٩٫٥', // Arabic decimal
        'غير متاح',
        'NaN',
        '--',
        '',
        '0.5',
        '-5',
        '150%',
        '9999',
        '99/99/2099',
        '45678',
        '2024-02-30',
        null,
        -999.99,
        1e12,
      ];

      for (var i = 0; i < 200; i++) {
        final excel = Excel.createExcel();
        final sheetNames = [
          'الأصناف',
          'العملاء',
          'عقود التقسيط',
          'الموردين',
          'Sheet1',
        ];
        final sheetName = sheetNames[i % sheetNames.length];
        final sheet = excel[sheetName];
        if (sheetName != 'Sheet1' && excel.sheets.containsKey('Sheet1')) {
          excel.delete('Sheet1');
        }

        final headers = [
          'الاسم',
          'الباركود',
          'السعر',
          'التكلفة',
          'الكمية',
          'النسبة %',
          'التاريخ',
          'المبلغ المتبقي',
          'رقم الهاتف',
        ];
        for (var c = 0; c < headers.length; c++) {
          sheet
              .cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0))
              .value = TextCellValue(headers[c]);
        }

        final rowCount = rng.nextInt(3) + 2;
        for (var r = 1; r <= rowCount; r++) {
          for (var c = 0; c < headers.length; c++) {
            final v = garbageValues[rng.nextInt(garbageValues.length)];
            final cell = sheet.cell(
              CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r),
            );
            if (v == null) {
              cell.value = null;
            } else if (v is num) {
              cell.value = DoubleCellValue(v.toDouble());
            } else {
              cell.value = TextCellValue(v.toString());
            }
          }
        }

        final encoded = excel.encode();
        expect(encoded, isNotNull);
        final bytes = Uint8List.fromList(encoded!);

        final preview = await service.analyzeMultiSheetWorkbook(
          bytes,
          lenientMode: i.isEven,
        );
        expect(preview, isA<WorkbookImportPreview>());
        expect(preview.issues, isA<List<ExcelRowIssue>>());
      }
    });
  });

  group('B) Concurrency & Double-Tap Attack (Future.wait on SQLite)', () {
    test('Double-tap POS checkout with same idempotencyKey + concurrent waiver discount remain consistent', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_conc_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}conc.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-fuzz',
      );
      final pinService = ManagerPinService(db, tx, bp, auth, gate);
      await pinService.setPin(pin: '1234', userId: 'admin-fuzz');
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final installmentsFacade = InstallmentsFacadeImpl(
        db,
        tx,
        bp,
        auth,
        gate,
        pinService,
      );

      final now = DateTime.now();
      final branchId = await bp.getBranchId();

      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 10000,
        cashierId: 'admin-fuzz',
        cashierName: 'مدير الاختبار',
      );

      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_conc_1',
              branchId: branchId,
              name: 'عميل التزامن',
              phone: '01000000001',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_conc_1',
              branchId: branchId,
              name: 'رجالي',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_conc_1',
              branchId: branchId,
              name: 'قميص اختبار',
              categoryId: 'cat_conc_1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var_conc_1',
              branchId: branchId,
              productId: 'prod_conc_1',
              sku: 'SKU-CONC-1',
              size: 'L',
              color: 'أزرق',
              costPrice: 10000,
              sellPrice: 20000,
              quantity: const Value(10),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 1) Double-tap POS checkout with identical operationId (idempotencyKey)
      const doubleTapItem = {
        'variantId': 'var_conc_1',
        'name': 'قميص اختبار',
        'color': 'أزرق',
        'size': 'L',
        'qty': 2,
        'price': 20000,
        'cost': 10000,
      };
      final saleIds = await Future.wait([
        posDs.checkout(
          items: const [doubleTapItem],
          total: 40000,
          cashierId: 'admin-fuzz',
          shiftId: shift.id,
          paymentMethod: 'cash',
          operationId: 'double-tap-sale-001',
        ),
        posDs.checkout(
          items: const [doubleTapItem],
          total: 40000,
          cashierId: 'admin-fuzz',
          shiftId: shift.id,
          paymentMethod: 'cash',
          operationId: 'double-tap-sale-001',
        ),
      ]);

      expect(saleIds[0], equals(saleIds[1]));

      final allSales = await db.select(db.sales).get();
      expect(allSales.length, 1);

      final variantAfter = await (db.select(
        db.productVariants,
      )..where((v) => v.id.equals('var_conc_1'))).getSingle();
      expect(variantAfter.quantity, 8); // deducted once (10 - 2)

      // 2) Concurrent applyWaiverDiscount on contract with remaining = 1000 piasters
      final instSaleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var_conc_1',
            'name': 'قميص اختبار',
            'color': 'أزرق',
            'size': 'L',
            'qty': 1,
            'price': 1000,
            'cost': 500,
          },
        ],
        total: 1000,
        cashierId: 'admin-fuzz',
        customerId: 'cust_conc_1',
        shiftId: shift.id,
        paymentMethod: 'installment',
        operationId: 'inst-sale-conc-001',
      );

      final contractRes = await installmentsFacade.createContract(
        saleId: instSaleId,
        customerId: 'cust_conc_1',
        totalPiasters: 1000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: now,
        pin: '1234',
      );
      expect(
        contractRes.isRight(),
        isTrue,
        reason: 'createContract failed: $contractRes',
      );
      final contract = contractRes.getOrElse(
        () => throw StateError('Contract creation failed'),
      );
      expect(contract.remainingPiasters, 1000);

      final waiverResults = await Future.wait([
        installmentsFacade.applyWaiverDiscount(
          contractId: contract.id,
          waiverPiasters: 600,
          reason: 'سماح متزامن 1',
          pin: '1234',
        ),
        installmentsFacade.applyWaiverDiscount(
          contractId: contract.id,
          waiverPiasters: 600,
          reason: 'سماح متزامن 2',
          pin: '1234',
        ),
      ]);

      final successes = waiverResults.where((r) => r.isRight()).length;
      final failures = waiverResults.where((r) => r.isLeft()).length;
      expect(successes, 1);
      expect(failures, 1);

      final updatedContract = await (db.select(
        db.customerInstallments,
      )..where((c) => c.id.equals(contract.id))).getSingle();
      expect(updatedContract.remainingPiasters, 400);
      expect(updatedContract.remainingPiasters, greaterThanOrEqualTo(0));
    });

    test('Concurrent recordPayment (600 + 600 on 1000 remaining) succeeds once without negative balance or duplicate movements', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_rec_pay_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}rec_pay.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-fuzz',
      );
      final pinService = ManagerPinService(db, tx, bp, auth, gate);
      await pinService.setPin(pin: '1234', userId: 'admin-fuzz');
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final installmentsFacade = InstallmentsFacadeImpl(
        db,
        tx,
        bp,
        auth,
        gate,
        pinService,
      );

      final now = DateTime.now();
      final branchId = await bp.getBranchId();
      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 10000,
        cashierId: 'admin-fuzz',
        cashierName: 'مدير الاختبار',
      );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_rp_1',
              branchId: branchId,
              name: 'عميل سداد متزامن',
              phone: '01000000002',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_rp_1',
              branchId: branchId,
              name: 'رجالي',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_rp_1',
              branchId: branchId,
              name: 'جاكيت',
              categoryId: 'cat_rp_1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var_rp_1',
              branchId: branchId,
              productId: 'prod_rp_1',
              sku: 'SKU-RP-1',
              size: 'M',
              color: 'أسود',
              costPrice: 500,
              sellPrice: 1000,
              quantity: const Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final saleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var_rp_1',
            'name': 'جاكيت',
            'color': 'أسود',
            'size': 'M',
            'qty': 1,
            'price': 1000,
            'cost': 500,
          },
        ],
        total: 1000,
        cashierId: 'admin-fuzz',
        customerId: 'cust_rp_1',
        shiftId: shift.id,
        paymentMethod: 'installment',
        operationId: 'sale-rp-001',
      );

      final contractRes = await installmentsFacade.createContract(
        saleId: saleId,
        customerId: 'cust_rp_1',
        totalPiasters: 1000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: now,
        pin: '1234',
      );
      final contract = contractRes.getOrElse(
        () => throw StateError('createContract failed'),
      );

      final payResults = await Future.wait([
        installmentsFacade.recordPayment(
          contractId: contract.id,
          amountPiasters: 600,
          paymentMethod: 'cash',
          pin: '1234',
          operationId: 'pay-op-1',
        ),
        installmentsFacade.recordPayment(
          contractId: contract.id,
          amountPiasters: 600,
          paymentMethod: 'cash',
          pin: '1234',
          operationId: 'pay-op-2',
        ),
      ]);

      final successes = payResults.where((r) => r.isRight()).length;
      final failures = payResults.where((r) => r.isLeft()).length;
      expect(successes, 1);
      expect(failures, 1);

      final updated = await (db.select(
        db.customerInstallments,
      )..where((c) => c.id.equals(contract.id))).getSingle();
      expect(updated.remainingPiasters, 400);
      expect(updated.remainingPiasters, greaterThanOrEqualTo(0));

      final payments = await (db.select(
        db.installmentPayments,
      )..where((p) => p.customerInstallmentId.equals(contract.id))).get();
      expect(payments.length, 1);

      final movements = await (db.select(
        db.cashMovements,
      )..where((m) => m.shiftId.equals(shift.id))).get();
      expect(movements.length, 1);
    });

    test('Concurrent settleContractEarly succeeds once without duplicate EARLY_SETTLEMENT or cash_movements', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_settle_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}settle.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-fuzz',
      );
      final pinService = ManagerPinService(db, tx, bp, auth, gate);
      await pinService.setPin(pin: '1234', userId: 'admin-fuzz');
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final installmentsFacade = InstallmentsFacadeImpl(
        db,
        tx,
        bp,
        auth,
        gate,
        pinService,
      );

      final now = DateTime.now();
      final branchId = await bp.getBranchId();
      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 10000,
        cashierId: 'admin-fuzz',
        cashierName: 'مدير الاختبار',
      );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_se_1',
              branchId: branchId,
              name: 'عميل تسوية متزامنة',
              phone: '01000000003',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_se_1',
              branchId: branchId,
              name: 'رجالي',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_se_1',
              branchId: branchId,
              name: 'معطف',
              categoryId: 'cat_se_1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var_se_1',
              branchId: branchId,
              productId: 'prod_se_1',
              sku: 'SKU-SE-1',
              size: 'XL',
              color: 'رمادي',
              costPrice: 5000,
              sellPrice: 10000,
              quantity: const Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final saleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var_se_1',
            'name': 'معطف',
            'color': 'رمادي',
            'size': 'XL',
            'qty': 1,
            'price': 10000,
            'cost': 5000,
          },
        ],
        total: 10000,
        cashierId: 'admin-fuzz',
        customerId: 'cust_se_1',
        shiftId: shift.id,
        paymentMethod: 'installment',
        operationId: 'sale-se-001',
      );

      final contractRes = await installmentsFacade.createContract(
        saleId: saleId,
        customerId: 'cust_se_1',
        totalPiasters: 10000,
        downPaymentPiasters: 0,
        interestBp: 1000,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now,
        pin: '1234',
      );
      final contract = contractRes.getOrElse(
        () => throw StateError('createContract failed'),
      );

      final settleResults = await Future.wait([
        installmentsFacade.settleContractEarly(
          contractId: contract.id,
          waivedInterestPiasters: 0,
          paymentMethod: 'cash',
          pin: '1234',
        ),
        installmentsFacade.settleContractEarly(
          contractId: contract.id,
          waivedInterestPiasters: 0,
          paymentMethod: 'cash',
          pin: '1234',
        ),
      ]);

      final successes = settleResults.where((r) => r.isRight()).length;
      final failures = settleResults.where((r) => r.isLeft()).length;
      expect(successes, 1);
      expect(failures, 1);

      final updated = await (db.select(
        db.customerInstallments,
      )..where((c) => c.id.equals(contract.id))).getSingle();
      expect(updated.status, 'completed');
      expect(updated.remainingPiasters, 0);

      final earlyRows = await (db.select(db.installmentPayments)
            ..where(
              (p) =>
                  p.customerInstallmentId.equals(contract.id) &
                  p.receiptNumber.equals('EARLY_SETTLEMENT'),
            ))
          .get();
      expect(earlyRows.length, 1);

      final movements = await (db.select(
        db.cashMovements,
      )..where((m) => m.shiftId.equals(shift.id))).get();
      expect(movements.length, 1);
    });

    test('Concurrent processReturn for full sale qty succeeds once without double stock/cash refund', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_ret_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}ret.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final returnsDs = ReturnsLocalDataSourceImpl(db, bp, tx, invDs);

      final now = DateTime.now();
      final branchId = await bp.getBranchId();
      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 100000,
        cashierId: 'admin-fuzz',
        cashierName: 'مدير الاختبار',
      );
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_ret_1',
              branchId: branchId,
              name: 'رجالي',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_ret_1',
              branchId: branchId,
              name: 'بنطلون',
              categoryId: 'cat_ret_1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var_ret_1',
              branchId: branchId,
              productId: 'prod_ret_1',
              sku: 'SKU-RET-1',
              size: '34',
              color: 'كحلي',
              costPrice: 10000,
              sellPrice: 20000,
              quantity: const Value(10),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final saleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var_ret_1',
            'name': 'بنطلون',
            'color': 'كحلي',
            'size': '34',
            'qty': 2,
            'price': 20000,
            'cost': 10000,
          },
        ],
        total: 40000,
        cashierId: 'admin-fuzz',
        shiftId: shift.id,
        paymentMethod: 'cash',
        operationId: 'sale-ret-001',
      );

      final saleItems = await (db.select(
        db.saleItems,
      )..where((s) => s.saleId.equals(saleId))).get();
      final saleItem = saleItems.single;

      final returnItem = ReturnItemEntity(
        saleItemId: saleItem.id,
        variantId: 'var_ret_1',
        productName: 'بنطلون',
        color: 'كحلي',
        size: '34',
        maxQty: 2,
        qty: 2,
        refundUnitPrice: 20000,
      );

      Future<bool> tryReturn() async {
        try {
          await returnsDs.processReturn(
            saleId: saleId,
            items: [returnItem],
            reason: 'مرتجع متزامن',
            userId: 'admin-fuzz',
            paymentMethod: 'cash',
          );
          return true;
        } catch (_) {
          return false;
        }
      }

      final retResults = await Future.wait([tryReturn(), tryReturn()]);
      final successes = retResults.where((ok) => ok).length;
      final failures = retResults.where((ok) => !ok).length;
      expect(successes, 1);
      expect(failures, 1);

      final variantAfter = await (db.select(
        db.productVariants,
      )..where((v) => v.id.equals('var_ret_1'))).getSingle();
      expect(variantAfter.quantity, 10); // 10 - 2 + 2 = 10 (not 12!)

      final returnRows = await (db.select(
        db.returns,
      )..where((r) => r.saleId.equals(saleId))).get();
      expect(returnRows.length, 1);

      final refundMovements = await (db.select(db.cashMovements)
            ..where(
              (m) =>
                  m.shiftId.equals(shift.id) &
                  m.type.equals('refund') &
                  m.direction.equals('out'),
            ))
          .get();
      expect(refundMovements.length, 1);
    });

    test('Concurrent openShift & concurrent closeShift each succeed exactly once', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_shift_conc_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File('${tempDir.path}${Platform.pathSeparator}shift_conc.sqlite');
      final db = AppDatabase(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
            rawDb.execute('PRAGMA busy_timeout = 5000;');
          },
        ),
      );
      addTearDown(db.close);

      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      await shiftDs.setShiftsEnabled(true);

      Future<bool> tryOpen() async {
        try {
          await shiftDs.openShift(
            openingBalance: 50000,
            cashierId: 'admin-fuzz',
            cashierName: 'مدير الاختبار',
          );
          return true;
        } catch (_) {
          return false;
        }
      }

      final openResults = await Future.wait([tryOpen(), tryOpen()]);
      expect(openResults.where((ok) => ok).length, 1);
      expect(openResults.where((ok) => !ok).length, 1);

      final shiftsAfterOpen = await db.select(db.shifts).get();
      expect(shiftsAfterOpen.length, 1);
      final openedShift = shiftsAfterOpen.single;

      Future<bool> tryClose() async {
        try {
          await shiftDs.closeShift(
            countedBalance: 50000,
            shiftId: openedShift.id,
            userId: 'admin-fuzz',
          );
          return true;
        } catch (_) {
          return false;
        }
      }

      final closeResults = await Future.wait([tryClose(), tryClose()]);
      expect(closeResults.where((ok) => ok).length, 1);
      expect(closeResults.where((ok) => !ok).length, 1);

      final closedShift = await (db.select(
        db.shifts,
      )..where((s) => s.id.equals(openedShift.id))).getSingle();
      expect(closedShift.closedAt, isNotNull);
    });
  });

  group('C) Arabic Path & Backup Resilience (LocalBackupService)', () {
    test('VACUUM INTO & .pending_restore work cleanly in Arabic path with spaces', () async {
      final rootTemp = await Directory.systemTemp.createTemp('bay3ah_ar_');
      addTearDown(() async {
        if (rootTemp.existsSync()) {
          await rootTemp.delete(recursive: true);
        }
      });

      final arabicDir = Directory(
        '${rootTemp.path}${Platform.pathSeparator}نسخة احتياطية عميل ١',
      );
      await arabicDir.create(recursive: true);

      final liveDbFile = File(
        '${arabicDir.path}${Platform.pathSeparator}قاعدة البيانات الرئيسية.sqlite',
      );

      final db = AppDatabase(NativeDatabase(liveDbFile));
      final tx = TxWriter(db);
      final bp = BranchProvider(db);
      final auth = _StubAuth();
      final gate = FeatureGate(db, auth, tx, bp);

      final now = DateTime.now();
      final branchId = await bp.getBranchId();
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_ar_1',
              branchId: branchId,
              name: 'أحمد محمد عبد الله',
              phone: '01012345678',
              createdAt: now,
              updatedAt: now,
            ),
          );

      final backupService = LocalBackupService(
        db,
        gate,
        defaultBackupDirProvider: () async => arabicDir,
        liveDbFileProvider: () async => liveDbFile,
      );

      final backupFilePath =
          '${arabicDir.path}${Platform.pathSeparator}نسخة يومية ٢٠٢٦.sqlite';
      final backupResult = await backupService.createBackup(
        targetFilePath: backupFilePath,
      );
      expect(File(backupResult.filePath).existsSync(), isTrue);
      expect(backupResult.sizeBytes, greaterThan(0));

      final validationError = await backupService.validateBackupFile(
        backupResult.filePath,
      );
      expect(validationError, isNull);

      // Mutate live DB after backup
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_ar_after',
              branchId: branchId,
              name: 'عميل بعد النسخة',
              phone: '01099999999',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Restore from backup (stages .pending_restore & applies swap)
      final restoreRes = await backupService.restoreFromBackup(
        sourceBackupPath: backupResult.filePath,
      );
      expect(File(restoreRes.safetyBackupPath).existsSync(), isTrue);

      await LocalBackupService.applyPendingRestoreIfPresent(liveDbFile);
      expect(
        File('${liveDbFile.path}${LocalBackupService.pendingRestoreSuffix}')
            .existsSync(),
        isFalse,
      );

      final reopenedDb = AppDatabase(NativeDatabase(liveDbFile));
      addTearDown(reopenedDb.close);

      final integrityRows = await reopenedDb
          .customSelect('PRAGMA integrity_check')
          .get();
      expect(integrityRows.first.read<String>('integrity_check'), 'ok');

      final customers = await reopenedDb.select(reopenedDb.customers).get();
      expect(customers.map((c) => c.id), ['cust_ar_1']);
      expect(customers.first.name, 'أحمد محمد عبد الله');
    });
  });
}
