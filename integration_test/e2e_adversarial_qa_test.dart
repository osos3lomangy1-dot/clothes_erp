import 'dart:convert';
import 'dart:io';

import 'package:clothes_erp/core/constants/app_colors.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/layout/main_layout.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/theme/app_branding.dart';
import 'package:clothes_erp/core/theme/app_theme.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:clothes_erp/features/customers/domain/repositories/customer_repository.dart';
import 'package:clothes_erp/features/dashboard/presentation/screens/admin_dashboard_screen.dart';
import 'package:clothes_erp/features/installments/data/services/installment_automation_settings_service.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/partners/domain/entities/partner_entity.dart';
import 'package:clothes_erp/features/partners/domain/repositories/partner_repository.dart';
import 'package:clothes_erp/features/partners/presentation/cubits/partners_cubit.dart';
import 'package:clothes_erp/features/partners/presentation/screens/partners_screen.dart';
import 'package:clothes_erp/features/shifts/presentation/screens/shift_screen.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

class _InMemoryAuthLocalDataSource implements AuthLocalDataSource {
  UserModel? _user;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

Uint8List _encodeWorkbook(Excel excel) {
  final encoded = excel.encode();
  if (encoded == null) {
    throw StateError('Failed to encode Excel workbook');
  }
  return Uint8List.fromList(encoded);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase testDb;
  late UserModel adminUser;

  setUp(() async {
    await getIt.reset();
    AppBranding.apply(AppBrandingConfig.defaults);
    await configureDependencies();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AuthLocalDataSource>(_InMemoryAuthLocalDataSource());
    tempDir = await Directory.systemTemp.createTemp('bay3ah_e2e_adv_');
    final dbFile = File(
      '${tempDir.path}${Platform.pathSeparator}adversarial_e2e.sqlite',
    );
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    adminUser = UserModel(
      id: 'admin-adv',
      name: 'مهندس الجودة',
      email: 'qa@bay3ah.local',
      role: 'admin',
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
    );
    await getIt<AuthLocalDataSource>().cacheUser(adminUser);

    final now = DateTime.now();
    await testDb.into(testDb.users).insertOnConflictUpdate(
          UsersCompanion.insert(
            id: adminUser.id,
            branchId: 'default',
            username: 'admin_adv',
            displayName: adminUser.name,
            passwordHash: 'h',
            passwordSalt: 's',
            role: 'admin',
            createdAt: now,
            updatedAt: now,
          ),
        );
    final gate = getIt<FeatureGate>();
    await gate.setMeta('setup.completed', '1', userId: adminUser.id);
    await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: adminUser.id);
    await gate.setFeatureEnabled(FeatureKeys.partners, true, userId: adminUser.id);
    await gate.setMeta('payment.installment', '1', userId: adminUser.id);
    await getIt<ManagerPinService>().setPin(pin: '1234', userId: adminUser.id);
  });

  tearDown(() async {
    AppBranding.apply(AppBrandingConfig.defaults);
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> seedCustomerAndSale({
    required String custId,
    required String saleId,
    required int totalPiasters,
    String phone = '01012340001',
    String name = 'عميل عدائي',
    String paymentMethod = 'installment',
  }) async {
    final now = DateTime.now();
    await testDb.into(testDb.customers).insertOnConflictUpdate(
          CustomersCompanion.insert(
            id: custId,
            branchId: 'default',
            name: name,
            phone: phone,
            createdAt: now,
            updatedAt: now,
          ),
        );
    await testDb.into(testDb.sales).insertOnConflictUpdate(
          SalesCompanion.insert(
            id: saleId,
            branchId: 'default',
            shortRef: saleId.toUpperCase(),
            cashierId: adminUser.id,
            customerId: Value(custId),
            subtotal: totalPiasters,
            discountType: 'none',
            total: totalPiasters,
            paymentMethod: paymentMethod,
            date: now.subtract(const Duration(days: 5)),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  testWidgets(
    'Adversarial 1 (Installments Chaos): invalid payments, 3x overpayment clamp, 2x policy idempotency, double/last deferral, early settle & waiver guards, customer delete protection',
    (tester) async {
      final facade = getIt<InstallmentsFacade>();
      final now = DateTime.now();

      // 1) Zero, negative, and 3x overpayment attacks
      await seedCustomerAndSale(
        custId: 'cust-chaos-1',
        saleId: 'sale-chaos-1',
        totalPiasters: 300000,
        phone: '01020000001',
      );
      final c1Res = await facade.createContract(
        saleId: 'sale-chaos-1',
        customerId: 'cust-chaos-1',
        totalPiasters: 300000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 3,
        startDate: now,
        pin: '1234',
      );
      expect(c1Res.isRight(), isTrue);
      final c1 = c1Res.getOrElse(() => throw Exception());

      final zeroPay = await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 0,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(zeroPay.isLeft(), isTrue);

      final negPay = await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: -5000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(negPay.isLeft(), isTrue);

      // Overpayment 3x total (900,000 piasters on 300,000 contract) must be safely rejected (no negative balance)
      final overPay = await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 900000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(overPay.isLeft(), isTrue);
      final c1Untouched = (await facade.getContract(c1.id)).getOrElse(() => throw Exception());
      expect(c1Untouched.remainingPiasters, 300000);

      // Exact full payment closes contract cleanly
      final exactFullPay = await facade.recordPayment(
        contractId: c1.id,
        amountPiasters: 300000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(exactFullPay.isRight(), isTrue);
      final c1After = (await facade.getContract(c1.id)).getOrElse(() => throw Exception());
      expect(c1After.remainingPiasters, 0);
      expect(c1After.status, 'completed');

      // Deleting customer with installment history / contracts must not crash
      final delCustRes = await getIt<CustomerRepository>().deleteCustomer('cust-chaos-1');
      // c1 is completed, let's also test with an ACTIVE contract below to verify strict active block
      expect(delCustRes.isRight(), isTrue);

      // 2) Active contract: applyAutomationPolicyToExistingContracts idempotency (run twice)
      await seedCustomerAndSale(
        custId: 'cust-chaos-2',
        saleId: 'sale-chaos-2',
        totalPiasters: 303000,
        phone: '01020000002',
      );
      final autoSvc = getIt<InstallmentAutomationSettingsService>();
      await autoSvc.save(
        const InstallmentAutomationSettings(
          underpaymentBehavior: InstallmentUnderpaymentBehavior.keepOpen,
        ),
      );
      final c2 = (await facade.createContract(
        saleId: 'sale-chaos-2',
        customerId: 'cust-chaos-2',
        totalPiasters: 303000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 3,
        startDate: now,
        pin: '1234',
      )).getOrElse(() => throw Exception());

      // Customer with ACTIVE contract MUST be blocked from deletion safely
      final blockDel = await getIt<CustomerRepository>().deleteCustomer('cust-chaos-2');
      expect(blockDel.isLeft(), isTrue);

      await facade.recordPayment(
        contractId: c2.id,
        amountPiasters: 100000, // 1000 EGP on 1010 EGP installment -> 10 EGP rem
        paymentMethod: 'cash',
        pin: '1234',
      );
      const mergeSettings = InstallmentAutomationSettings(
        excessBehavior: InstallmentExcessBehavior.next,
        underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
        underpaymentDestination: InstallmentUnderpaymentDestination.next,
        smallRemainderThresholdPiasters: 10000,
      );
      await autoSvc.save(mergeSettings);
      final firstRunClosed = await facade.applyAutomationPolicyToExistingContracts(mergeSettings);
      expect(firstRunClosed, greaterThanOrEqualTo(1));
      final metaBeforeSecond = await (testDb.select(testDb.appMeta)
            ..where((m) => m.key.equals('installment.promissory_notes')))
          .getSingleOrNull();
      final deferralsCountBefore = metaBeforeSecond == null
          ? 0
          : ((jsonDecode(metaBeforeSecond.value) as Map)[c2.id]?['deferrals'] as List?)?.length ?? 0;

      // Second run MUST be strictly idempotent (0 closed, no duplicate deferral!)
      final secondRunClosed = await facade.applyAutomationPolicyToExistingContracts(mergeSettings);
      expect(secondRunClosed, 0);
      final metaAfterSecond = await (testDb.select(testDb.appMeta)
            ..where((m) => m.key.equals('installment.promissory_notes')))
          .getSingleOrNull();
      final deferralsCountAfter = metaAfterSecond == null
          ? 0
          : ((jsonDecode(metaAfterSecond.value) as Map)[c2.id]?['deferrals'] as List?)?.length ?? 0;
      expect(deferralsCountAfter, deferralsCountBefore);

      // 3) Double deferral on same installment + deferring LAST installment (mergeRemainderIntoNext & mergeRemainderIntoLast)
      await seedCustomerAndSale(
        custId: 'cust-chaos-3',
        saleId: 'sale-chaos-3',
        totalPiasters: 300000,
        phone: '01020000003',
      );
      final c3 = (await facade.createContract(
        saleId: 'sale-chaos-3',
        customerId: 'cust-chaos-3',
        totalPiasters: 300000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 3,
        startDate: now,
        pin: '1234',
      )).getOrElse(() => throw Exception());

      await facade.recordPayment(
        contractId: c3.id,
        amountPiasters: 50000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      final defFirst = await facade.deferInstallment(
        contractId: c3.id,
        installmentNumber: 1,
        mode: InstallmentDeferralMode.mergeRemainderIntoNext,
        reason: 'ترحيل أول',
        pin: '1234',
      );
      expect(defFirst.isRight(), isTrue);

      // Deferring the same closed/merged installment #1 again MUST fail safely
      final defDouble = await facade.deferInstallment(
        contractId: c3.id,
        installmentNumber: 1,
        mode: InstallmentDeferralMode.mergeRemainderIntoLast,
        reason: 'ترحيل مكرر',
        pin: '1234',
      );
      expect(defDouble.isLeft(), isTrue);

      // Defer LAST installment (#3) with mergeRemainderIntoLast -> must NOT lose principal
      final defLast = await facade.deferInstallment(
        contractId: c3.id,
        installmentNumber: 3,
        mode: InstallmentDeferralMode.mergeRemainderIntoLast,
        reason: 'ترحيل القسط الأخير',
        pin: '1234',
      );
      expect(defLast.isRight(), isTrue);
      final c3AfterLast = (await facade.getContract(c3.id)).getOrElse(() => throw Exception());
      expect(c3AfterLast.remainingPiasters, 250000);

      // Also test mergeRemainderIntoNext on LAST installment of another contract
      await seedCustomerAndSale(
        custId: 'cust-chaos-3b',
        saleId: 'sale-chaos-3b',
        totalPiasters: 200000,
        phone: '01020000033',
      );
      final c3b = (await facade.createContract(
        saleId: 'sale-chaos-3b',
        customerId: 'cust-chaos-3b',
        totalPiasters: 200000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 2,
        startDate: now,
        pin: '1234',
      )).getOrElse(() => throw Exception());
      final defLastNext = await facade.deferInstallment(
        contractId: c3b.id,
        installmentNumber: 2,
        mode: InstallmentDeferralMode.mergeRemainderIntoNext,
        reason: 'ترحيل القسط الأخير للتالي',
        pin: '1234',
      );
      expect(defLastNext.isRight(), isTrue);
      final c3bUpdated = (await facade.getContract(c3b.id)).getOrElse(() => throw Exception());
      expect(c3bUpdated.remainingPiasters, 200000);

      // 4) Oversized waiver + Early settlement + post-settlement attack
      await seedCustomerAndSale(
        custId: 'cust-chaos-4',
        saleId: 'sale-chaos-4',
        totalPiasters: 100000,
        phone: '01020000004',
      );
      final c4 = (await facade.createContract(
        saleId: 'sale-chaos-4',
        customerId: 'cust-chaos-4',
        totalPiasters: 100000,
        downPaymentPiasters: 0,
        interestBp: 2000, // 20% interest -> total 1200 EGP
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 4,
        startDate: now,
        pin: '1234',
      )).getOrElse(() => throw Exception());

      final giantWaiver = await facade.applyWaiverDiscount(
        contractId: c4.id,
        waiverPiasters: 500000, // > 120000
        reason: 'سماح مستحيل',
        pin: '1234',
      );
      expect(giantWaiver.isLeft(), isTrue);

      final settleOk = await facade.settleContractEarly(
        contractId: c4.id,
        waivedInterestPiasters: 10000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(settleOk.isRight(), isTrue);

      // Post-settlement payment or waiver MUST be rejected
      final postPay = await facade.recordPayment(
        contractId: c4.id,
        amountPiasters: 1000,
        paymentMethod: 'cash',
        pin: '1234',
      );
      expect(postPay.isLeft(), isTrue);

      final postWaiver = await facade.applyWaiverDiscount(
        contractId: c4.id,
        waiverPiasters: 1000,
        reason: 'سماح بعد التسوية',
        pin: '1234',
      );
      expect(postWaiver.isLeft(), isTrue);
    },
  );

  testWidgets(
    'Adversarial 2 (Messy Excel Chaos): text in numbers, invalid remaining > total-down, interest + 10 EGP remainder, 3x re-import (skip -> update smaller -> update larger)',
    (tester) async {
      final autoSvc = getIt<InstallmentAutomationSettingsService>();
      await autoSvc.save(
        const InstallmentAutomationSettings(
          excessBehavior: InstallmentExcessBehavior.next,
          underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
          underpaymentDestination: InstallmentUnderpaymentDestination.next,
          smallRemainderThresholdPiasters: 10000, // 100 EGP
        ),
      );
      final wbSvc = getIt<ExcelWorkbookService>();

      Excel buildChaosWorkbook(double paymentAmount) {
        final excel = Excel.createExcel();
        excel.delete('Sheet1');
        final instSheet = excel[ExcelWorkbookService.sheetInstallments];
        final paySheet = excel[ExcelWorkbookService.sheetInstallmentPayments];
        instSheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('هاتف العميل'),
          TextCellValue('اسم العميل'),
          TextCellValue('أصل المبلغ قبل التقسيط / الكاش (ج.م)'),
          TextCellValue('المقدم (ج.م)'),
          TextCellValue('نسبة الفائدة (%)'),
          TextCellValue('عدد الأقساط'),
          TextCellValue('المتبقي الحالي (ج.م)'),
          TextCellValue('تاريخ البداية'),
        ]);
        // Bad row 1: non-numeric text inside number columns
        instSheet.appendRow([
          TextCellValue('BAD-TEXT-1'),
          TextCellValue('01030000001'),
          TextCellValue('عميل نصي'),
          TextCellValue('ألف جنيه'),
          TextCellValue('بدون'),
          TextCellValue('عشرة'),
          TextCellValue('ثلاثة'),
          TextCellValue(''),
          TextCellValue('2026-10-01'),
        ]);
        // Bad row 2: remaining > total - down
        instSheet.appendRow([
          TextCellValue('BAD-REM-1'),
          TextCellValue('01030000002'),
          TextCellValue('عميل رصيد خطأ'),
          DoubleCellValue(1000),
          DoubleCellValue(200),
          DoubleCellValue(0),
          IntCellValue(4),
          DoubleCellValue(1500),
          TextCellValue('2026-10-01'),
        ]);
        // Valid row with 10% interest: 3000 principal + 10% = 3300 total over 3 months (1100 EGP/installment)
        instSheet.appendRow([
          TextCellValue('CHAOS-INT-1'),
          TextCellValue('01030000003'),
          TextCellValue('عميل فائدة فوضوي'),
          DoubleCellValue(3000),
          DoubleCellValue(0),
          DoubleCellValue(10),
          IntCellValue(3),
          TextCellValue(''),
          TextCellValue('2026-10-01'),
        ]);

        paySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
        ]);
        paySheet.appendRow([
          TextCellValue('CHAOS-INT-1'),
          TextCellValue('عميل فائدة فوضوي'),
          TextCellValue('2026-10-05'),
          DoubleCellValue(paymentAmount),
          TextCellValue('نقدي'),
          TextCellValue('RCPT-CHAOS-1'),
        ]);
        return excel;
      }

      // Pass 1: initial chaotic workbook: text-error row rejected, BAD-REM-1 handled safely without ArgumentError, CHAOS-INT-1 imported cleanly
      final p1 = await wbSvc.analyzeMultiSheetWorkbook(
        _encodeWorkbook(buildChaosWorkbook(1090)),
      );
      expect(p1.issues.where((i) => i.severity == ExcelIssueSeverity.error), isNotEmpty);
      // BAD-TEXT-1 rejected cleanly, leaving CHAOS-INT-1 and legacy BAD-REM-1
      expect(p1.newInstallments.length, 2);
      final r1 = await wbSvc.executeWorkbookImport(preview: p1, userId: adminUser.id);
      expect(r1.installmentsAdded, 2);
      expect(r1.installmentPaymentsAdded, 1);

      var dbContract = (await testDb.select(testDb.customerInstallments).get())
          .firstWhere((c) => c.totalPiasters == 300000 && c.interestBp == 1000);
      expect(dbContract.remainingPiasters, 221000); // 3300 - 1090

      // Pass 2: re-import exact same file with default SKIP
      final p2 = await wbSvc.analyzeMultiSheetWorkbook(
        _encodeWorkbook(buildChaosWorkbook(1090)),
      );
      expect(p2.installmentPaymentConflicts.length, 1);
      final r2 = await wbSvc.executeWorkbookImport(preview: p2, userId: adminUser.id);
      expect(r2.installmentsAdded, 0);
      expect(r2.installmentPaymentsAdded, 0);
      dbContract = (await testDb.select(testDb.customerInstallments).get())
          .firstWhere((c) => c.totalPiasters == 300000 && c.interestBp == 1000);
      expect(dbContract.remainingPiasters, 221000);

      // Pass 3a: re-import with SMALLER payment (1050 EGP) and action = UPDATE
      final p3Small = await wbSvc.analyzeMultiSheetWorkbook(
        _encodeWorkbook(buildChaosWorkbook(1050)),
      );
      for (final c in p3Small.installmentPaymentConflicts) {
        c.action = ExcelConflictAction.update;
      }
      await wbSvc.executeWorkbookImport(preview: p3Small, userId: adminUser.id);
      dbContract = (await testDb.select(testDb.customerInstallments).get())
          .firstWhere((c) => c.totalPiasters == 300000 && c.interestBp == 1000);
      expect(dbContract.remainingPiasters, 225000); // 3300 - 1050

      // Pass 3b: re-import with LARGER payment (1200 EGP) and action = UPDATE
      final p3Large = await wbSvc.analyzeMultiSheetWorkbook(
        _encodeWorkbook(buildChaosWorkbook(1200)),
      );
      for (final c in p3Large.installmentPaymentConflicts) {
        c.action = ExcelConflictAction.update;
      }
      await wbSvc.executeWorkbookImport(preview: p3Large, userId: adminUser.id);
      dbContract = (await testDb.select(testDb.customerInstallments).get())
          .firstWhere((c) => c.totalPiasters == 300000 && c.interestBp == 1000);
      expect(dbContract.remainingPiasters, 210000); // 3300 - 1200
      final payments = await testDb.select(testDb.installmentPayments).get();
      expect(payments.length, 1); // No duplicate payments!
    },
  );

  testWidgets(
    'Adversarial 3 (Partners Chaos): <=0 & >100% validation, zero/neg/overdraft transactions, safe partner deletion with history, legal_case & written_off math',
    (tester) async {
      final repo = getIt<PartnerRepository>();
      final cubit = getIt<PartnersCubit>();
      final now = DateTime.now();

      // 1) Reject percentage <= 0 or sum > 100%
      final zeroPct = await repo.savePartner(
        PartnerEntity(id: 'p-z', name: 'صفر', percentage: 0, createdAt: now),
      );
      expect(zeroPct.isLeft(), isTrue);

      final negPct = await repo.savePartner(
        PartnerEntity(id: 'p-n', name: 'سالب', percentage: -10, createdAt: now),
      );
      expect(negPct.isLeft(), isTrue);

      final ok60 = await repo.savePartner(
        PartnerEntity(
          id: 'p-60',
          name: 'شريك أول',
          percentage: 60,
          capital: 10000000, // 100,000 EGP
          createdAt: now,
        ),
      );
      expect(ok60.isRight(), isTrue);

      final over50 = await repo.savePartner(
        PartnerEntity(id: 'p-50', name: 'شريك متجاوز', percentage: 50, createdAt: now),
      );
      expect(over50.isLeft(), isTrue); // 60 + 50 = 110% > 100%

      await cubit.loadData();

      // 2) Zero / negative / overdraft deposits & withdrawals
      expect(
        await cubit.recordDeposit(partnerId: 'p-60', amount: 0, category: 'cash'),
        isFalse,
      );
      expect(
        await cubit.recordDeposit(partnerId: 'p-60', amount: -100, category: 'cash'),
        isFalse,
      );
      expect(
        await cubit.recordWithdrawal(partnerId: 'p-60', amount: 0, type: 'profit'),
        isFalse,
      );
      expect(
        await cubit.recordWithdrawal(partnerId: 'p-60', amount: -100, type: 'profit'),
        isFalse,
      );

      // Valid deposit 10,000 EGP (1,000,000 piasters)
      expect(
        await cubit.recordDeposit(partnerId: 'p-60', amount: 1000000, category: 'cash'),
        isTrue,
      );
      // Refund > remainingDeposited (1,500,000 > 1,000,000) -> MUST fail
      expect(
        await cubit.refundDeposit(partnerId: 'p-60', amount: 1500000),
        isFalse,
      );
      // Capital withdrawal > capital (20,000,000 > 10,000,000) -> MUST fail
      expect(
        await cubit.recordWithdrawal(partnerId: 'p-60', amount: 20000000, type: 'capital'),
        isFalse,
      );

      // Delete partner with deposits & withdrawals -> clean deletion, no FK crash
      await cubit.deletePartner('p-60');
      expect((await repo.getPartners()).getOrElse(() => []), isEmpty);

      // 3) Installment profit mode + legal_case + written_off isolation in capital snapshot
      await testDb.into(testDb.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-p',
              branchId: 'default',
              name: 'أزياء',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.products).insert(
            ProductsCompanion.insert(
              id: 'prod-p',
              branchId: 'default',
              name: 'منتج شركاء',
              categoryId: 'cat-p',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-p',
              branchId: 'default',
              productId: 'prod-p',
              sku: 'P-1',
              color: 'أسود',
              size: 'L',
              costPrice: 60000,
              sellPrice: 100000,
              quantity: const Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Active installment: total 1000 EGP, cost 600 EGP, paid 500 EGP -> +200 EGP profit collected, 500 EGP remaining
      await seedCustomerAndSale(
        custId: 'cust-p-act',
        saleId: 'sale-p-act',
        totalPiasters: 100000,
        phone: '01040000001',
      );
      await testDb.into(testDb.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si-act',
              branchId: 'default',
              saleId: 'sale-p-act',
              variantId: 'var-p',
              productName: 'منتج شركاء',
              color: 'أسود',
              size: 'L',
              qty: 1,
              priceSnapshot: 100000,
              costSnapshot: 60000,
              lineTotal: 100000,
              createdAt: now,
            ),
          );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci-p-act',
              branchId: 'default',
              saleId: 'sale-p-act',
              customerId: 'cust-p-act',
              totalPiasters: 100000,
              principalPiasters: 100000,
              interestBp: 0,
              monthlyAmountPiasters: 50000,
              remainingPiasters: 50000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              createdBy: adminUser.id,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'ip-p-act',
              branchId: 'default',
              customerInstallmentId: 'ci-p-act',
              amountPiasters: 50000,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: adminUser.id,
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Legal case contract: remaining 700 EGP (must appear ONLY in legalCaseInstallmentsRemaining)
      await seedCustomerAndSale(
        custId: 'cust-p-leg',
        saleId: 'sale-p-leg',
        totalPiasters: 70000,
        phone: '01040000002',
      );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci-p-leg',
              branchId: 'default',
              saleId: 'sale-p-leg',
              customerId: 'cust-p-leg',
              totalPiasters: 70000,
              principalPiasters: 70000,
              interestBp: 0,
              monthlyAmountPiasters: 35000,
              remainingPiasters: 70000,
              durationMonths: 2,
              status: const Value('active'),
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              createdBy: adminUser.id,
              createdAt: now,
              updatedAt: now,
            ),
          );
      final facade = getIt<InstallmentsFacade>();
      final legRes = await facade.updateLegalStatus(
        contractId: 'ci-p-leg',
        isLegalCase: true,
      );
      expect(legRes.isRight(), isTrue);
      expect(
        (await facade.getContract('ci-p-leg')).getOrElse(() => throw Exception()).status,
        'legal_case',
      );

      // Written-off contract: excluded from BOTH active & legal capital remaining, loss reflected when includeCollectedInstallments == true
      await seedCustomerAndSale(
        custId: 'cust-p-bad',
        saleId: 'sale-p-bad',
        totalPiasters: 100000,
        phone: '01040000003',
      );
      await testDb.into(testDb.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si-bad',
              branchId: 'default',
              saleId: 'sale-p-bad',
              variantId: 'var-p',
              productName: 'منتج شركاء',
              color: 'أسود',
              size: 'L',
              qty: 1,
              priceSnapshot: 100000,
              costSnapshot: 60000,
              lineTotal: 100000,
              createdAt: now,
            ),
          );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci-p-bad',
              branchId: 'default',
              saleId: 'sale-p-bad',
              customerId: 'cust-p-bad',
              totalPiasters: 100000,
              principalPiasters: 100000,
              interestBp: 0,
              monthlyAmountPiasters: 50000,
              remainingPiasters: 90000,
              durationMonths: 2,
              status: const Value('active'),
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              createdBy: adminUser.id,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'ip-p-bad',
              branchId: 'default',
              customerInstallmentId: 'ci-p-bad',
              amountPiasters: 10000,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: adminUser.id,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await getIt<ManagerPinService>().setPin(pin: '1234', userId: adminUser.id);
      final badRes = await facade.writeOffBadDebt(
        contractId: 'ci-p-bad',
        reason: 'تعثر نهائي',
        pin: '1234',
      );
      expect(badRes.isRight(), isTrue);
      expect(
        (await facade.getContract('ci-p-bad')).getOrElse(() => throw Exception()).status,
        'written_off',
      );

      final conservative = (await repo.getProfitSummary(
        from: now.subtract(const Duration(days: 1)),
        to: now.add(const Duration(days: 1)),
        includeCollectedInstallments: false,
      )).getOrElse(() => throw Exception());
      expect(conservative.installmentCollectedProfit, 0);

      final inclusive = (await repo.getProfitSummary(
        from: now.subtract(const Duration(days: 1)),
        to: now.add(const Duration(days: 1)),
        includeCollectedInstallments: true,
      )).getOrElse(() => throw Exception());
      // +20000 (ci-p-act) + (10000 - 60000 = -50000) (ci-p-bad) = -30000
      expect(inclusive.installmentCollectedProfit, -30000);

      final snap = (await repo.computeStoreCapitalSnapshot()).getOrElse(() => throw Exception());
      expect(snap.activeInstallmentsRemaining, 50000);
      expect(snap.legalCaseInstallmentsRemaining, 70000);
      expect(snap.inventoryCostValue, 300000); // 5 * 60000

      await cubit.close();
    },
  );

  testWidgets(
    'Adversarial 4 (UI & Layout Chaos): rapid multi-screen navigation, radar push/pop, Partners tabs, InstallmentDetail actions menu, ShiftScreen no-back, 950x680 & 1366x768 zero errors',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final now = DateTime.now();
      await seedCustomerAndSale(
        custId: 'cust-ui-adv',
        saleId: 'sale-ui-adv',
        totalPiasters: 120000,
        phone: '01050000001',
        name: 'عميل واجهة عدائي',
      );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-ui-adv',
              branchId: 'default',
              saleId: 'sale-ui-adv',
              customerId: 'cust-ui-adv',
              totalPiasters: 120000,
              principalPiasters: 120000,
              interestBp: 0,
              monthlyAmountPiasters: 30000,
              remainingPiasters: 90000,
              durationMonths: 4,
              startDate: now.subtract(const Duration(days: 2)),
              endDate: now.add(const Duration(days: 120)),
              createdBy: adminUser.id,
              createdAt: now.subtract(const Duration(days: 2)),
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud-ui-adv',
              branchId: 'default',
              userId: adminUser.id,
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst-ui-adv',
              oldValue: const Value('95000'),
              newValue: const Value('90000'),
              createdAt: now.subtract(const Duration(minutes: 20)),
            ),
          );
      await getIt<PartnerRepository>().savePartner(
        PartnerEntity(
          id: 'p-ui-adv',
          name: 'شريك فوضى UI',
          percentage: 100,
          capital: 1000000,
          createdAt: now,
        ),
      );

      final authCubit = getIt<AuthCubit>();
      Widget wrap(Widget child) => MultiBlocProvider(
            providers: [BlocProvider<AuthCubit>.value(value: authCubit)],
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: MaterialApp(
                theme: AppTheme.build(
                  primary: AppColors.primary,
                  secondary: AppColors.secondary,
                ),
                home: child,
              ),
            ),
          );

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final size in const [Size(950, 680), Size(1366, 768)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        // 1) Dashboard -> Radar dialog -> Contract Detail -> open 'إجراءات أخرى' -> Back to Dashboard
        await tester.pumpWidget(wrap(const AdminDashboardScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('radar_evidence_item_0_0')));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(find.text('تفاصيل عقد التقسيط'), findsOneWidget);

        // Open 'إجراءات أخرى' popup menu then close it
        final moreBtn = find.text('إجراءات أخرى');
        if (moreBtn.evaluate().isNotEmpty) {
          await tester.tap(moreBtn);
          await tester.pumpAndSettle();
          expect(find.text('سداد مبكر / تسوية'), findsOneWidget);
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
        }

        // Pop back to Dashboard
        await tester.tap(find.byIcon(Icons.arrow_forward_rounded).first);
        await tester.pumpAndSettle(const Duration(milliseconds: 400));
        expect(find.text('لوحة تحكم المدير العام'), findsOneWidget);

        // 2) PartnersScreen rapid tab + profit mode switches
        await tester.pumpWidget(wrap(const PartnersScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 400));
        for (var i = 0; i < 3; i++) {
          await tester.tap(find.byKey(const Key('partners_tab_capital')));
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tap(find.byKey(const Key('partners_tab_distribution')));
          await tester.pump(const Duration(milliseconds: 60));
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('profit_mode_installments_chip')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('profit_mode_conservative_chip')));
        await tester.pumpAndSettle();

        // 3) ShiftScreen inside MainLayout hides back button
        await tester.pumpWidget(
          wrap(
            const MainLayout(
              currentRoute: '/shifts',
              child: ShiftScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 400));
        expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
      }

      expect(
        errors,
        isEmpty,
        reason:
            'Expected zero FlutterError / RenderFlex overflow across 950x680 and 1366x768',
      );
    },
  );
}
