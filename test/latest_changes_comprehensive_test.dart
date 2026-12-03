import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/utils/arabic_text_helper.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/customers/domain/repositories/customer_repository.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/installments_list_cubit.dart';
import 'package:clothes_erp/features/partners/data/datasources/partners_local_data_source.dart';
import 'package:dartz/dartz.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAuth implements AuthLocalDataSource {
  UserModel _user = UserModel(
    id: 'u_comp',
    name: 'مدير الاختبار',
    email: 'comp@bay3ah.local',
    role: 'admin',
    isActive: true,
    createdAt: DateTime(2026, 1, 1),
  );
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async {}
}

class _FakeCustomerRepo implements CustomerRepository {
  List<CustomerEntity> customers = [];
  @override
  Future<Either<Failure, List<CustomerEntity>>> getCustomers({
    String? search,
  }) async {
    if (search == null || search.trim().isEmpty) return Right(customers);
    return Right(
      customers
          .where((c) => ArabicTextHelper.containsNormalized(c.name, search))
          .toList(),
    );
  }

  @override
  Future<Either<Failure, CustomerEntity?>> getCustomerById(String id) async =>
      Right(customers.where((c) => c.id == id).firstOrNull);
  @override
  Future<Either<Failure, void>> addCustomer(CustomerEntity customer) async =>
      const Right(null);
  @override
  Future<Either<Failure, void>> updateCustomer(CustomerEntity customer) async =>
      const Right(null);
  @override
  Future<Either<Failure, void>> deleteCustomer(String id) async =>
      const Right(null);
}

Uint8List _encodeExcel(Excel excel) => Uint8List.fromList(excel.encode()!);

void main() {
  late AppDatabase db;
  late BranchProvider bp;
  late TxWriter tx;
  late _FakeAuth auth;
  late FeatureGate gate;
  late ManagerPinService pinService;
  late InstallmentsFacadeImpl facade;
  late ExcelWorkbookService excelService;
  late PartnersLocalDataSourceImpl partnersDs;
  late _FakeCustomerRepo customerRepo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    bp = BranchProvider(db);
    tx = TxWriter(db);
    auth = _FakeAuth();
    gate = FeatureGate(db, auth, tx, bp);
    await gate.setFeatureEnabled(
      FeatureKeys.installments,
      true,
      userId: 'u_comp',
    );
    pinService = ManagerPinService(db, tx, bp, auth, gate);
    await pinService.setPin(pin: '1234', userId: 'u_comp');
    facade = InstallmentsFacadeImpl(db, tx, bp, auth, gate, pinService);
    excelService = ExcelWorkbookService(db, bp, tx);
    partnersDs = PartnersLocalDataSourceImpl(db);
    customerRepo = _FakeCustomerRepo();

    final now = DateTime(2026, 10, 1);
    await db.into(db.users).insert(
          UsersCompanion.insert(
            id: 'u_comp',
            branchId: 'b1',
            username: 'admin_comp',
            displayName: 'مدير الاختبار',
            role: 'admin',
            passwordHash: 'h',
            passwordSalt: 's',
            createdAt: now,
            updatedAt: now,
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  test(
    '1. Excel re-import prevents duplicate installment_payments with excess=next and allows new 3rd payment',
    () async {
      Uint8List buildWb(List<List<CellValue>> paymentRows) {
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
        instSheet.appendRow([
          TextCellValue('EXC-COMP-1'),
          TextCellValue('01012340000'),
          TextCellValue('عميل شامل'),
          DoubleCellValue(5000),
          DoubleCellValue(0),
          DoubleCellValue(0),
          IntCellValue(5),
          DoubleCellValue(2500),
          TextCellValue('2026-09-01'),
        ]);
        paySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
          TextCellValue('ملاحظات'),
          TextCellValue('توجيه الزيادة (اختياري)'),
        ]);
        for (final r in paymentRows) {
          paySheet.appendRow(r);
        }
        return _encodeExcel(excel);
      }

      final initialPayments = <List<CellValue>>[
        [
          TextCellValue('EXC-COMP-1'),
          TextCellValue('عميل شامل'),
          TextCellValue('2026-10-01'),
          DoubleCellValue(1500),
          TextCellValue('نقدي'),
          TextCellValue('REC-C-1'),
          TextCellValue('دفعة أولى بزيادة'),
          TextCellValue('التالي'),
        ],
        [
          TextCellValue('EXC-COMP-1'),
          TextCellValue('عميل شامل'),
          TextCellValue('2026-11-01'),
          DoubleCellValue(1000),
          TextCellValue('نقدي'),
          TextCellValue('REC-C-2'),
          TextCellValue('دفعة ثانية'),
          TextCellValue(''),
        ],
      ];

      final bytes1 = buildWb(initialPayments);
      final p1 = await excelService.analyzeMultiSheetWorkbook(bytes1);
      expect(
        p1.issues.where((i) => i.severity == ExcelIssueSeverity.error),
        isEmpty,
      );
      final r1 = await excelService.executeWorkbookImport(
        preview: p1,
        userId: 'u_comp',
      );
      expect(r1.installmentsAdded, 1);
      expect(r1.installmentPaymentsAdded, 2);

      // Re-import same workbook -> 0 added, warning emitted, remaining unchanged
      final p2 = await excelService.analyzeMultiSheetWorkbook(bytes1);
      expect(
        p2.issues.any(
          (i) =>
              i.entity == ExcelImportEntity.installmentPayments &&
              i.severity == ExcelIssueSeverity.warning,
        ),
        isTrue,
      );
      final r2 = await excelService.executeWorkbookImport(
        preview: p2,
        userId: 'u_comp',
      );
      expect(r2.installmentPaymentsAdded, 0);
      expect((await db.select(db.installmentPayments).get()).length, 2);
      expect(
        (await db.select(db.customerInstallments).get()).first.remainingPiasters,
        250000,
      );

      // 3rd import with new payment -> 1 added, total 3, remaining 150,000
      final bytes3 = buildWb([
        ...initialPayments,
        [
          TextCellValue('EXC-COMP-1'),
          TextCellValue('عميل شامل'),
          TextCellValue('2026-12-01'),
          DoubleCellValue(1000),
          TextCellValue('نقدي'),
          TextCellValue('REC-C-3'),
          TextCellValue('دفعة ثالثة'),
          TextCellValue(''),
        ],
      ]);
      final p3 = await excelService.analyzeMultiSheetWorkbook(bytes3);
      final r3 = await excelService.executeWorkbookImport(
        preview: p3,
        userId: 'u_comp',
      );
      expect(r3.installmentPaymentsAdded, 1);
      expect((await db.select(db.installmentPayments).get()).length, 3);
      expect(
        (await db.select(db.customerInstallments).get()).first.remainingPiasters,
        150000,
      );
    },
  );

  test(
    '2. InstallmentsListCubit nextDueByContractId matches buildScheduleWithReschedule first !isPaid after excess + waiver + payments',
    () async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final startDate = today.subtract(const Duration(days: 100));
      final firstDueDate = today.subtract(const Duration(days: 80));

      customerRepo.customers = [
        CustomerEntity(
          id: 'c_list',
          name: 'عبدالرحمن أحمد',
          phone: '01099998888',
          createdAt: now,
        ),
      ];
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'c_list',
              branchId: 'b1',
              name: 'عبدالرحمن أحمد',
              phone: '01099998888',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 's_list',
              branchId: 'b1',
              shortRef: 'SLIST1',
              cashierId: 'u_comp',
              customerId: const Value('c_list'),
              subtotal: 500000,
              discountType: 'none',
              total: 500000,
              paymentMethod: 'installment',
              date: startDate,
              createdAt: startDate,
              updatedAt: startDate,
            ),
          );

      final createRes = await facade.createContract(
        saleId: 's_list',
        customerId: 'c_list',
        totalPiasters: 500000,
        downPaymentPiasters: 0,
        interestBp: 4800,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 10,
        startDate: startDate,
        firstDueDate: firstDueDate,
        pin: '1234',
      );
      final contract = createRes.getOrElse(() => throw StateError('fail'));

      // Pay 3 installments with [EXCESS_TO_NEXT] and [WAIVER_FROM_LAST]
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 74000,
        paymentMethod: 'cash',
        paidAt: firstDueDate,
        notes: '[EXCESS_TO_NEXT] دفعة 1',
        pin: '1234',
      );
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 74000,
        paymentMethod: 'cash',
        paidAt: firstDueDate.add(const Duration(days: 30)),
        pin: '1234',
      );
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 74000,
        paymentMethod: 'cash',
        paidAt: firstDueDate.add(const Duration(days: 60)),
        pin: '1234',
      );
      await facade.applyWaiverDiscount(
        contractId: contract.id,
        waiverPiasters: 10000,
        pin: '1234',
        reason: '[WAIVER_FROM_LAST] خصم',
      );

      final updated = (await facade.getContract(contract.id))
          .getOrElse(() => throw StateError('missing'));
      final payments = (await facade.listPayments(contract.id))
          .getOrElse(() => const []);
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: updated,
        payments: payments,
      );
      final firstPending = built.allocations.firstWhere((a) => !a.isPaid);

      final cubit = InstallmentsListCubit(facade, customerRepo);
      await cubit.loadContracts();
      final mapped = cubit.state.nextDueByContractId[contract.id];
      expect(mapped, isNotNull);
      expect(mapped!.dueDate, firstPending.entry.dueDate);
      expect(mapped.remainingPiasters, firstPending.remainingPiasters);
      await cubit.close();
    },
  );

  test(
    '3. PartnersLocalDataSource profit modes + store capital snapshot on same DB',
    () async {
      final now = DateTime(2026, 11, 15, 12, 0);
      final sec = now.millisecondsSinceEpoch ~/ 1000;

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat_c',
              branchId: 'b1',
              name: 'أحذية',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod_c',
              branchId: 'b1',
              name: 'حذاء',
              categoryId: 'cat_c',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var_c',
              branchId: 'b1',
              productId: 'prod_c',
              sku: 'SKU-C1',
              color: 'بني',
              size: '42',
              quantity: const Value(4),
              costPrice: 5000,
              sellPrice: 10000,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_p',
              branchId: 'b1',
              name: 'عميل شركاء',
              phone: '01033334444',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Cash sale: 10,000 rev, 5,000 cost => 5,000 profit
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 's_cash_p',
              branchId: 'b1',
              shortRef: 'SCP1',
              cashierId: 'u_comp',
              subtotal: 10000,
              discountType: 'none',
              total: 10000,
              paymentMethod: 'cash',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si_cash_p',
              branchId: 'b1',
              saleId: 's_cash_p',
              variantId: 'var_c',
              productName: 'حذاء',
              color: 'بني',
              size: '42',
              qty: 1,
              priceSnapshot: 10000,
              costSnapshot: 5000,
              lineTotal: 10000,
              createdAt: now,
            ),
          );

      // New active installment: total 10,000, cost 5,000, down 5,000 (50% => +2,500 profit)
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 's_inst_p',
              branchId: 'b1',
              shortRef: 'SIP1',
              cashierId: 'u_comp',
              customerId: const Value('cust_p'),
              subtotal: 10000,
              discountType: 'none',
              total: 10000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si_inst_p',
              branchId: 'b1',
              saleId: 's_inst_p',
              variantId: 'var_c',
              productName: 'حذاء',
              color: 'بني',
              size: '42',
              qty: 1,
              priceSnapshot: 10000,
              costSnapshot: 5000,
              lineTotal: 10000,
              createdAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_p_new',
              branchId: 'b1',
              saleId: 's_inst_p',
              customerId: 'cust_p',
              totalPiasters: 10000,
              downPaymentPiasters: const Value(5000),
              principalPiasters: 5000,
              interestBp: 0,
              monthlyAmountPiasters: 2500,
              remainingPiasters: 5000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('active'),
              createdBy: 'u_comp',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Legacy MIGRATION contract with 2,000 payment
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_p_mig',
              branchId: 'b1',
              saleId: 'MIGRATION-P1',
              customerId: 'cust_p',
              totalPiasters: 6000,
              downPaymentPiasters: const Value(0),
              principalPiasters: 6000,
              interestBp: 0,
              monthlyAmountPiasters: 2000,
              remainingPiasters: 4000,
              durationMonths: 3,
              startDate: now,
              endDate: now.add(const Duration(days: 90)),
              status: const Value('active'),
              createdBy: 'u_comp',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'pay_p_mig',
              branchId: 'b1',
              customerInstallmentId: 'ci_p_mig',
              amountPiasters: 2000,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: 'u_comp',
              createdAt: now,
              updatedAt: now,
            ),
          );

      await db.into(db.cashMovements).insert(
            CashMovementsCompanion.insert(
              id: 'cm_p1',
              branchId: 'b1',
              type: 'sale',
              method: 'cash',
              direction: 'in',
              amountPiasters: 15000,
              createdAt: sec,
              updatedAt: sec,
            ),
          );
      await db.into(db.suppliers).insert(
            SuppliersCompanion.insert(
              id: 'sup_p1',
              branchId: 'b1',
              name: 'مورد شامل',
              balance: const Value(3000),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final cons = await partnersDs.getProfitSummary();
      expect(cons.netProfit, 5000);
      expect(cons.installmentCollectedProfit, 0);
      expect(cons.legacyInstallmentCollections, 2000);

      final inc = await partnersDs.getProfitSummary(
        includeCollectedInstallments: true,
      );
      expect(inc.installmentCollectedProfit, 2500);
      expect(inc.netProfit, 7500);
      expect(inc.legacyInstallmentCollections, 2000);

      final snap = await partnersDs.computeStoreCapitalSnapshot();
      expect(snap.inventoryCostValue, 20000); // 4 * 5,000
      expect(snap.activeInstallmentsRemaining, 9000); // 5,000 + 4,000
      expect(snap.cashTreasuryNet, 15000);
      expect(snap.suppliersBalance, 3000);
      expect(snap.totalCapital(withLegalCases: false), 41000);
    },
  );

  test(
    '4. ArabicTextHelper normalized customer search + AppUpdateService silent script flags',
    () async {
      customerRepo.customers = [
        CustomerEntity(
          id: 'c_ar_1',
          name: 'عبدالرحمن أحمد فاطمة',
          phone: '0101',
          createdAt: DateTime(2026, 1, 1),
        ),
      ];
      final res = await customerRepo.getCustomers(search: 'عبد الرحمن احمد فاطمه');
      expect(res.getOrElse(() => []).length, 1);

      final installerScript = AppUpdateService.buildInstallerLaunchScript(
        r'C:\Temp\bay3ah_setup.exe',
      );
      expect(installerScript, isNot(contains('timeout /t')));
      expect(
        installerScript,
        contains('/SILENT /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS'),
      );

      final portableScript = AppUpdateService.buildPortableUpdateScript(
        r'C:\Temp\new.exe',
        r'C:\App\bay3ah.exe',
      );
      expect(portableScript, isNot(contains('timeout /t')));
      expect(portableScript, contains('ping -n 2 127.0.0.1 >nul'));
    },
  );
}
