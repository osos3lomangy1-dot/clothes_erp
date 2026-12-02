import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _MatrixStubAuth implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-matrix',
        name: 'مدير مصفوفة التقسيط',
        email: 'matrix@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late TxWriter tx;
  late BranchProvider bp;
  late _MatrixStubAuth auth;
  late FeatureGate gate;
  late ManagerPinService pinService;
  late ShiftLocalDataSourceImpl shiftDs;
  late InstallmentsFacadeImpl facade;
  late String branchId;
  const pin = '1234';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tx = TxWriter(db);
    bp = BranchProvider(db);
    auth = _MatrixStubAuth();
    gate = FeatureGate(db, auth, tx, bp);
    await gate.setFeatureEnabled(
      FeatureKeys.installments,
      true,
      userId: 'admin-matrix',
    );
    pinService = ManagerPinService(db, tx, bp, auth, gate);
    await pinService.setPin(pin: pin, userId: 'admin-matrix');
    shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
    await shiftDs.setShiftsEnabled(true);
    await shiftDs.openShift(
      openingBalance: 100000,
      cashierId: 'admin-matrix',
      cashierName: 'مدير مصفوفة التقسيط',
    );
    facade = InstallmentsFacadeImpl(db, tx, bp, auth, gate, pinService);
    branchId = await bp.getBranchId();
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedSaleAndCustomer(String suffix, {int total = 100000}) async {
    final now = DateTime.now();
    await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: 'cust_$suffix',
            branchId: branchId,
            name: 'عميل $suffix',
            phone: '010${suffix.hashCode.abs().toString().padLeft(8, '0').substring(0, 8)}',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: 'sale_$suffix',
            branchId: branchId,
            shortRef: 'MX-$suffix',
            cashierId: 'admin-matrix',
            customerId: Value('cust_$suffix'),
            subtotal: total,
            discountType: 'none',
            total: total,
            paymentMethod: 'installment',
            date: now,
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  group('Installments Exhaustive Matrix', () {
    test('1. Interest models (0%, percentTotal, fixed) & indivisible piaster remainder absorbed by last installment', () {
      final start = DateTime(2026, 1, 1);

      // 0% interest
      final zero = InstallmentCalculator.calculateSchedule(
        principalPiasters: 30000,
        downPaymentPiasters: 0,
        durationMonths: 3,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: 0,
        startDate: start,
      ).getOrElse(() => throw StateError('zero failed'));
      expect(zero.map((e) => e.amountPiasters).toList(), [10000, 10000, 10000]);

      // percentTotal + indivisible odd piasters (100001 / 3 = 33333, 33333, 33335)
      final odd = InstallmentCalculator.calculateSchedule(
        principalPiasters: 100001,
        downPaymentPiasters: 0,
        durationMonths: 3,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: 0,
        startDate: start,
      ).getOrElse(() => throw StateError('odd failed'));
      expect(odd.map((e) => e.amountPiasters).toList(), [33333, 33333, 33335]);
      expect(odd.fold<int>(0, (s, e) => s + e.amountPiasters), 100001);

      // percentTotal 15% on 200,000 (down 50,000 -> financed 150,000 -> interest 22,500)
      final pct = InstallmentCalculator.calculateSchedule(
        principalPiasters: 200000,
        downPaymentPiasters: 50000,
        durationMonths: 5,
        interestModel: InstallmentInterestModel.percentTotal,
        interestValue: 1500,
        startDate: start,
      ).getOrElse(() => throw StateError('pct failed'));
      expect(pct.fold<int>(0, (s, e) => s + e.amountPiasters), 172500);
      expect(pct.fold<int>(0, (s, e) => s + e.interestComponentPiasters), 22500);
    });

    test('2. Intervals (0, 7, 10, 15, 45), custom firstDueDate, and Jan 31 -> Feb 28/29 -> Mar 31 clamping', () {
      for (final interval in [0, 7, 10, 15, 45]) {
        final firstDue = DateTime(2026, 5, 10);
        final s = InstallmentCalculator.calculateSchedule(
          principalPiasters: 40000,
          downPaymentPiasters: 0,
          durationMonths: 4,
          interestModel: InstallmentInterestModel.fixed,
          interestValue: 0,
          startDate: DateTime(2026, 4, 1),
          intervalDays: interval,
          firstDueDate: firstDue,
        ).getOrElse(() => throw StateError('interval $interval failed'));
        expect(s.first.dueDate, firstDue);
        if (interval > 0) {
          expect(s[1].dueDate, firstDue.add(Duration(days: interval)));
        }
      }

      // Non-leap year: Jan 31 -> Feb 28 -> Mar 31
      final nonLeap = InstallmentCalculator.calculateSchedule(
        principalPiasters: 30000,
        downPaymentPiasters: 0,
        durationMonths: 3,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: 0,
        startDate: DateTime(2025, 1, 31),
        firstDueDate: DateTime(2025, 1, 31),
      ).getOrElse(() => throw StateError('nonLeap failed'));
      expect(nonLeap[0].dueDate, DateTime(2025, 1, 31));
      expect(nonLeap[1].dueDate, DateTime(2025, 2, 28));
      expect(nonLeap[2].dueDate, DateTime(2025, 3, 31));

      // Leap year: Jan 31 -> Feb 29 -> Mar 31
      final leap = InstallmentCalculator.calculateSchedule(
        principalPiasters: 30000,
        downPaymentPiasters: 0,
        durationMonths: 3,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: 0,
        startDate: DateTime(2024, 1, 31),
        firstDueDate: DateTime(2024, 1, 31),
      ).getOrElse(() => throw StateError('leap failed'));
      expect(leap[0].dueDate, DateTime(2024, 1, 31));
      expect(leap[1].dueDate, DateTime(2024, 2, 29));
      expect(leap[2].dueDate, DateTime(2024, 3, 31));
    });

    test('3. Waiver scenarios (7425-25=7400, waiver > interest, full waiver completion, post-reschedule waiver) with zero waiver cash_movements', () async {
      // 3a. 7,425 - 25 = 7,400 over 10 months + 3 payments (755, 750, 740)
      await seedSaleAndCustomer('w1', total: 600000);
      final now = DateTime.now();
      final c1 = (await facade.createContract(
        saleId: 'sale_w1',
        customerId: 'cust_w1',
        totalPiasters: 600000,
        downPaymentPiasters: 0,
        interestBp: 2375, // +142,500 = 742,500
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 10,
        startDate: now,
        pin: pin,
      )).getOrElse(() => throw StateError('c1 failed'));

      await facade.applyWaiverDiscount(
        contractId: c1.id,
        waiverPiasters: 2500,
        reason: 'سماح 25 ج.م',
        pin: pin,
      );
      await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 75500,
        paymentMethod: 'cash',
        pin: pin,
        paidAt: now.add(const Duration(days: 30)),
      );
      await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 75000,
        paymentMethod: 'cash',
        pin: pin,
        paidAt: now.add(const Duration(days: 60)),
      );
      await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 74000,
        paymentMethod: 'cash',
        pin: pin,
        paidAt: now.add(const Duration(days: 90)),
      );

      final reloaded1 = (await facade.getContract(c1.id)).getOrElse(() => throw StateError('reload1'));
      final pays1 = (await facade.listPayments(c1.id)).getOrElse(() => []);
      final built1 = InstallmentCalculator.buildScheduleWithReschedule(
        contract: reloaded1,
        payments: pays1,
      );
      for (final entry in built1.schedule) {
        expect(entry.amountPiasters, 74000);
      }
      expect(built1.allocations[2].isPaid, isTrue);
      expect(built1.allocations[9].paidFromExcessPiasters, 2500);
      expect(reloaded1.remainingPiasters, greaterThanOrEqualTo(0));

      // 3b. Waiver larger than interest (no negative balances)
      await seedSaleAndCustomer('w2', total: 10000);
      final c2 = (await facade.createContract(
        saleId: 'sale_w2',
        customerId: 'cust_w2',
        totalPiasters: 10000,
        downPaymentPiasters: 0,
        interestBp: 1000,
        interestModel: InstallmentInterestModel.fixed, // +1000 = 11000
        durationMonths: 2,
        startDate: now,
        pin: pin,
      )).getOrElse(() => throw StateError('c2 failed'));
      await facade.applyWaiverDiscount(
        contractId: c2.id,
        waiverPiasters: 3000, // > 1000 interest
        reason: 'سماح يتجاوز الفائدة',
        pin: pin,
      );
      final reloaded2 = (await facade.getContract(c2.id)).getOrElse(() => throw StateError('reload2'));
      expect(reloaded2.remainingPiasters, 8000);
      final built2 = InstallmentCalculator.buildScheduleWithReschedule(
        contract: reloaded2,
        payments: (await facade.listPayments(c2.id)).getOrElse(() => []),
      );
      expect(built2.schedule.fold<int>(0, (s, e) => s + e.amountPiasters), 8000);

      // 3c. Waiver equal to full remaining -> completed & remaining == 0
      await facade.applyWaiverDiscount(
        contractId: c2.id,
        waiverPiasters: 8000,
        reason: 'إقفال كامل بالسماح',
        pin: pin,
      );
      final completed2 = (await facade.getContract(c2.id)).getOrElse(() => throw StateError('comp2'));
      expect(completed2.status, 'completed');
      expect(completed2.remainingPiasters, 0);

      // 3d. Waiver after rescheduleContract
      await seedSaleAndCustomer('w3', total: 40000);
      final c3 = (await facade.createContract(
        saleId: 'sale_w3',
        customerId: 'cust_w3',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: now,
        pin: pin,
      )).getOrElse(() => throw StateError('c3 failed'));
      await facade.rescheduleContract(
        contractId: c3.id,
        newInstallmentsCount: 2,
        newIntervalDays: 30,
        newFirstDueDate: now.add(const Duration(days: 30)),
        extensionFeePiasters: 0,
        notes: 'تمديد',
        pin: pin,
      );
      await facade.applyWaiverDiscount(
        contractId: c3.id,
        waiverPiasters: 20000,
        reason: 'سماح بعد التمديد',
        pin: pin,
      );
      final reloaded3 = (await facade.getContract(c3.id)).getOrElse(() => throw StateError('reload3'));
      expect(reloaded3.remainingPiasters, 20000);

      // Verify ZERO INTEREST_WAIVER rows ever entered cash_movements
      final movements = await db.select(db.cashMovements).get();
      expect(movements.where((m) => m.amountPiasters == 2500), isEmpty);
      expect(movements.where((m) => m.amountPiasters == 3000), isEmpty);
      expect(movements.where((m) => m.amountPiasters == 8000), isEmpty);
    });

    test('4. All 4 deferral modes + SQLite round-trip (shiftRemaining, moveToEnd, carryRemainderToEnd, mergeRemainderIntoLast)', () async {
      final base = DateTime(2026, 6, 1);

      for (final mode in InstallmentDeferralMode.values) {
        final suffix = 'def_${mode.name}';
        await seedSaleAndCustomer(suffix, total: 30000);
        final c = (await facade.createContract(
          saleId: 'sale_$suffix',
          customerId: 'cust_$suffix',
          totalPiasters: 30000,
          downPaymentPiasters: 0,
          interestBp: 0,
          interestModel: InstallmentInterestModel.fixed,
          durationMonths: 3,
          startDate: base,
          pin: pin,
        )).getOrElse(() => throw StateError('create $suffix failed'));

        if (mode == InstallmentDeferralMode.carryRemainderToEnd ||
            mode == InstallmentDeferralMode.mergeRemainderIntoLast) {
          await facade.recordPayment(
            contractId: c.id,
            amountPiasters: 4000,
            paymentMethod: 'cash',
            pin: pin,
            paidAt: base.add(const Duration(seconds: 1)),
          );
        }

        final defRes = await facade.deferInstallment(
          contractId: c.id,
          installmentNumber: 1,
          mode: mode,
          reason: 'اختبار ${mode.name}',
          pin: pin,
          customDueDate: mode == InstallmentDeferralMode.customDate
              ? base.add(const Duration(days: 75))
              : null,
        );
        expect(defRes.isRight(), isTrue, reason: 'defer failed for ${mode.name}');

        final reloaded = (await facade.getContract(c.id)).getOrElse(() => throw StateError('reload $suffix'));
        final pays = (await facade.listPayments(c.id)).getOrElse(() => []);
        expect(reloaded.deferrals.single.mode, mode);

        final built = InstallmentCalculator.buildScheduleWithReschedule(
          contract: reloaded,
          payments: pays,
        );
        if (mode == InstallmentDeferralMode.mergeRemainderIntoLast) {
          expect(built.schedule.length, 3);
          expect(built.schedule[0].amountPiasters, 4000);
          expect(built.allocations[0].isPaid, isTrue);
          expect(built.schedule[2].amountPiasters, 16000);
        } else if (mode == InstallmentDeferralMode.carryRemainderToEnd) {
          expect(built.schedule.length, 4);
          expect(built.schedule[0].amountPiasters, 4000);
          expect(built.allocations[0].isPaid, isTrue);
          expect(built.schedule[3].amountPiasters, 6000);
        } else {
          expect(built.schedule.length, 3);
        }
      }
    });

    test('5. Early settlement (fullWaiver, prorated, customWaiver), reschedule with fee, cancelContract & overdue', () async {
      final start = DateTime(2026, 1, 1);

      // 5a. Calculator modes: fullWaiver, prorated, customWaiver
      final fullWaiver = InstallmentCalculator.calculateEarlySettlement(
        financedPrincipalPiasters: 100000,
        totalContractInterestPiasters: 20000,
        paidTowardsSchedulePiasters: 0,
        currentRemainingPiasters: 120000,
        durationMonths: 10,
        startDate: start,
        settlementDate: start.add(const Duration(days: 5)),
        mode: EarlySettlementMode.fullWaiver,
      );
      expect(fullWaiver.settlementAmountPiasters, 100000);
      expect(fullWaiver.waivedInterestPiasters, 20000);

      final prorated = InstallmentCalculator.calculateEarlySettlement(
        financedPrincipalPiasters: 100000,
        totalContractInterestPiasters: 20000,
        paidTowardsSchedulePiasters: 0,
        currentRemainingPiasters: 120000,
        durationMonths: 10,
        startDate: start,
        settlementDate: DateTime(2026, 4, 1), // 3 months
        mode: EarlySettlementMode.proportionalMonths,
      );
      expect(prorated.settlementAmountPiasters, 106000);
      expect(prorated.waivedInterestPiasters, 14000);

      final custom = InstallmentCalculator.calculateEarlySettlement(
        financedPrincipalPiasters: 100000,
        totalContractInterestPiasters: 20000,
        paidTowardsSchedulePiasters: 0,
        currentRemainingPiasters: 120000,
        durationMonths: 10,
        startDate: start,
        settlementDate: DateTime(2026, 4, 1),
        mode: EarlySettlementMode.customWaiver,
        customWaiverPiasters: 5000,
      );
      expect(custom.settlementAmountPiasters, 115000);
      expect(custom.waivedInterestPiasters, 5000);

      // 5b. DB settleContractEarly -> ONLY cash enters cash_movements, waiver excluded
      await seedSaleAndCustomer('es1', total: 100000);
      final cEs = (await facade.createContract(
        saleId: 'sale_es1',
        customerId: 'cust_es1',
        totalPiasters: 100000,
        downPaymentPiasters: 0,
        interestBp: 2000,
        interestModel: InstallmentInterestModel.percentTotal, // +20,000 = 120,000
        durationMonths: 10,
        startDate: start,
        pin: pin,
      )).getOrElse(() => throw StateError('es1 failed'));

      final esRes = await facade.settleContractEarly(
        contractId: cEs.id,
        waivedInterestPiasters: 15000,
        paymentMethod: 'cash',
        pin: pin,
      );
      expect(esRes.isRight(), isTrue);
      final cashMovesEs = await (db.select(
        db.cashMovements,
      )..where((m) => m.referenceId.equals(cEs.id))).get();
      expect(cashMovesEs.length, 1);
      expect(cashMovesEs.single.amountPiasters, 105000);

      // 5c. Overdue detection + cancelContract
      await seedSaleAndCustomer('ov1', total: 20000);
      final oldStart = DateTime.now().subtract(const Duration(days: 90));
      final cOv = (await facade.createContract(
        saleId: 'sale_ov1',
        customerId: 'cust_ov1',
        totalPiasters: 20000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: oldStart,
        pin: pin,
      )).getOrElse(() => throw StateError('ov1 failed'));
      final overdueList = (await facade.listOverdueContracts()).getOrElse(() => []);
      expect(overdueList.any((c) => c.id == cOv.id), isTrue);

      final cancelRes = await facade.cancelContract(
        contractId: cOv.id,
        reason: 'إلغاء باتفاق العميل',
        pin: pin,
      );
      expect(cancelRes.isRight(), isTrue);
      final cancelled = (await facade.getContract(cOv.id)).getOrElse(() => throw StateError('cancel reload'));
      expect(cancelled.status, 'cancelled');
    });

    test('6. Excess payment destination: default rolls to last (#4), while [EXCESS_TO_NEXT] deducts from next (#2)', () async {
      final now = DateTime(2026, 6, 1);

      // 6a. Default (no tag): 4 installments of 10,000, pay 15,000 -> deducts 5,000 from #4 (last)
      await seedSaleAndCustomer('ex_last', total: 40000);
      final cLast = (await facade.createContract(
        saleId: 'sale_ex_last',
        customerId: 'cust_ex_last',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now,
        pin: pin,
      )).getOrElse(() => throw StateError('cLast failed'));
      await facade.recordPayment(
        contractId: cLast.id,
        amountPiasters: 15000,
        paymentMethod: 'cash',
        pin: pin,
      );
      final builtLast = InstallmentCalculator.buildScheduleWithReschedule(
        contract: (await facade.getContract(cLast.id)).getOrElse(() => throw StateError('reload cLast')),
        payments: (await facade.listPayments(cLast.id)).getOrElse(() => []),
      );
      expect(builtLast.allocations[0].isPaid, isTrue);
      expect(builtLast.allocations[1].paidFromExcessPiasters, 0);
      expect(builtLast.allocations[1].remainingPiasters, 10000);
      expect(builtLast.allocations[3].paidFromExcessPiasters, 5000);
      expect(builtLast.allocations[3].remainingPiasters, 5000);

      // 6b. With [EXCESS_TO_NEXT]: 4 installments of 10,000, pay 15,000 -> deducts 5,000 from #2 (next), #4 remains 10,000
      await seedSaleAndCustomer('ex_next', total: 40000);
      final cNext = (await facade.createContract(
        saleId: 'sale_ex_next',
        customerId: 'cust_ex_next',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now,
        pin: pin,
      )).getOrElse(() => throw StateError('cNext failed'));
      await facade.recordPayment(
        contractId: cNext.id,
        amountPiasters: 15000,
        paymentMethod: 'cash',
        notes: '[EXCESS_TO_NEXT]',
        pin: pin,
      );
      final builtNext = InstallmentCalculator.buildScheduleWithReschedule(
        contract: (await facade.getContract(cNext.id)).getOrElse(() => throw StateError('reload cNext')),
        payments: (await facade.listPayments(cNext.id)).getOrElse(() => []),
      );
      expect(builtNext.allocations[0].isPaid, isTrue);
      expect(builtNext.allocations[1].paidFromExcessPiasters, 5000);
      expect(builtNext.allocations[1].remainingPiasters, 5000);
      expect(builtNext.allocations[3].paidFromExcessPiasters, 0);
      expect(builtNext.allocations[3].remainingPiasters, 10000);
    });

    test('7. Mid-contract waiver after paying #1 and #2 preserves paid installments and splits equally across #3 and #4', () async {
      final start = DateTime(2026, 6, 1);
      await seedSaleAndCustomer('mid_waiver', total: 40000);
      final c = (await facade.createContract(
        saleId: 'sale_mid_waiver',
        customerId: 'cust_mid_waiver',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: start,
        pin: pin,
      )).getOrElse(() => throw StateError('mid_waiver create failed'));

      // Pay #1 and #2 in full (10,000 each)
      await facade.recordPayment(
        contractId: c.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        paidAt: start.add(const Duration(days: 30)),
        pin: pin,
      );
      await facade.recordPayment(
        contractId: c.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        paidAt: start.add(const Duration(days: 60)),
        pin: pin,
      );

      await facade.applyWaiverDiscount(
        contractId: c.id,
        waiverPiasters: 5000,
        reason: 'سماح في منتصف العقد',
        pin: pin,
      );

      final reloaded = (await facade.getContract(c.id)).getOrElse(() => throw StateError('mid_waiver reload'));
      final pays = (await facade.listPayments(c.id)).getOrElse(() => []);
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: reloaded,
        payments: pays,
      );

      expect(reloaded.remainingPiasters, 15000);
      expect(built.schedule[0].amountPiasters, 10000);
      expect(built.schedule[1].amountPiasters, 10000);
      expect(built.allocations[0].isPaid, isTrue);
      expect(built.allocations[1].isPaid, isTrue);
      expect(built.allocations[0].paidFromExcessPiasters, 0);
      expect(built.allocations[1].paidFromExcessPiasters, 0);
      expect(built.schedule[2].amountPiasters, 7500);
      expect(built.schedule[3].amountPiasters, 7500);
      expect(built.allocations[2].remainingPiasters, 7500);
      expect(built.allocations[3].remainingPiasters, 7500);
    });

    test('8. [WAIVER_FROM_LAST] after paying #1 and #2 deducts 5,000 from #4 only and keeps #3 at 10,000', () async {
      final start = DateTime(2026, 6, 1);
      await seedSaleAndCustomer('waiver_last', total: 40000);
      final c = (await facade.createContract(
        saleId: 'sale_waiver_last',
        customerId: 'cust_waiver_last',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: start,
        pin: pin,
      )).getOrElse(() => throw StateError('waiver_last create failed'));

      await facade.recordPayment(
        contractId: c.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        paidAt: start.add(const Duration(days: 30)),
        pin: pin,
      );
      await facade.recordPayment(
        contractId: c.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        paidAt: start.add(const Duration(days: 60)),
        pin: pin,
      );

      await facade.applyWaiverDiscount(
        contractId: c.id,
        waiverPiasters: 5000,
        reason: 'خصم من آخر قسط [WAIVER_FROM_LAST]',
        pin: pin,
      );

      final reloaded = (await facade.getContract(c.id)).getOrElse(() => throw StateError('waiver_last reload'));
      final pays = (await facade.listPayments(c.id)).getOrElse(() => []);
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: reloaded,
        payments: pays,
      );

      expect(reloaded.remainingPiasters, 15000);
      expect(built.schedule[0].amountPiasters, 10000);
      expect(built.schedule[1].amountPiasters, 10000);
      expect(built.allocations[0].isPaid, isTrue);
      expect(built.allocations[1].isPaid, isTrue);
      expect(built.schedule[2].amountPiasters, 10000);
      expect(built.allocations[2].remainingPiasters, 10000);
      expect(built.schedule[3].amountPiasters, 5000);
      expect(built.allocations[3].remainingPiasters, 5000);
    });

    test(
      'تأجيل قسط واحد لتاريخ مخصص (customDate) يحدّث تاريخه ويرتب الجدول زمنياً عبر SQLite',
      () async {
        await seedSaleAndCustomer('custom_defer', total: 40000);
        final created = await facade.createContract(
          saleId: 'sale_custom_defer',
          customerId: 'cust_custom_defer',
          totalPiasters: 40000,
          downPaymentPiasters: 0,
          interestBp: 0,
          interestModel: InstallmentInterestModel.fixed,
          durationMonths: 4,
          startDate: DateTime(2026, 1, 1),
          pin: pin,
        );
        final c = created.getOrElse(() => throw StateError('create failed'));

        final customDate = DateTime(2026, 5, 20);
        final deferRes = await facade.deferInstallment(
          contractId: c.id,
          installmentNumber: 2,
          mode: InstallmentDeferralMode.customDate,
          reason: 'تأجيل القسط الثاني ليوم 20 مايو',
          pin: pin,
          customDueDate: customDate,
        );
        expect(deferRes.isRight(), isTrue);

        final reloaded = (await facade.getContract(c.id))
            .getOrElse(() => throw StateError('custom_defer reload'));
        final pays = (await facade.listPayments(c.id)).getOrElse(() => []);
        final built = InstallmentCalculator.buildScheduleWithReschedule(
          contract: reloaded,
          payments: pays,
        );

        expect(built.schedule.length, 4);
        expect(built.schedule[0].installmentNumber, 1);
        expect(built.schedule[0].dueDate, DateTime(2026, 2, 1));
        expect(built.schedule[0].isDeferred, isFalse);

        expect(built.schedule[1].installmentNumber, 2);
        expect(built.schedule[1].dueDate, DateTime(2026, 4, 1));
        expect(built.schedule[1].isDeferred, isFalse);

        expect(built.schedule[2].installmentNumber, 3);
        expect(built.schedule[2].dueDate, DateTime(2026, 5, 1));
        expect(built.schedule[2].isDeferred, isFalse);

        expect(built.schedule[3].installmentNumber, 4);
        expect(built.schedule[3].dueDate, DateTime(2026, 5, 20));
        expect(built.schedule[3].isDeferred, isTrue);
        expect(
          built.schedule[3].deferralReason,
          'تأجيل القسط الثاني ليوم 20 مايو',
        );
        expect(reloaded.endDate, DateTime(2026, 5, 20));
      },
    );
  });
}
