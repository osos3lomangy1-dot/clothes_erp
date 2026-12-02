import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/accounting_period_lock_service.dart';
import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/customers/data/datasources/customers_local_data_source.dart';
import 'package:clothes_erp/features/customers/data/repositories/customer_repository_impl.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/expenses/data/datasources/expenses_local_data_source.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/customer_credit_score.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_whatsapp_helper.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/purchases/data/datasources/purchases_local_data_source.dart';
import 'package:clothes_erp/features/purchases/domain/services/purchase_cost_alert.dart';
import 'package:clothes_erp/features/returns/data/datasources/returns_local_data_source.dart';
import 'package:clothes_erp/features/returns/domain/entities/return_item_entity.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAuthDs implements AuthLocalDataSource {
  UserModel? _user;
  void setUser(UserModel? u) => _user = u;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

void main() {
  late AppDatabase db;
  late BranchProvider branch;
  late TxWriter tx;
  late _FakeAuthDs auth;
  late FeatureGate gate;
  late ManagerPinService pinService;
  late AccountingPeriodLockService lockService;
  late AnomalyRadarService radarService;
  late CustomerRepositoryImpl customerRepo;
  late InstallmentsFacadeImpl installmentsFacade;
  late InventoryLocalDataSource inventoryDs;
  late ReturnsLocalDataSourceImpl returnsDs;
  late ExpensesLocalDataSourceImpl expensesDs;
  late PurchasesLocalDataSourceImpl purchasesDs;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    branch = BranchProvider(db);
    tx = TxWriter(db);
    auth = _FakeAuthDs()
      ..setUser(
        UserModel(
          id: 'u1',
          name: 'المدير',
          email: 'admin@test.local',
          role: 'admin',
          isActive: true,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
    gate = FeatureGate(db, auth, tx, branch);
    await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: 'u1');
    pinService = ManagerPinService(db, tx, branch, auth, gate);
    await pinService.setPin(pin: '1234', userId: 'u1');

    lockService = AccountingPeriodLockService(db, pinService);
    radarService = AnomalyRadarService(db);
    final customersDs = CustomersLocalDataSourceImpl(db, branch, tx);
    customerRepo = CustomerRepositoryImpl(customersDs, gate);
    installmentsFacade = InstallmentsFacadeImpl(
      db,
      tx,
      branch,
      auth,
      gate,
      pinService,
    );
    inventoryDs = InventoryLocalDataSource(db, branch, tx);
    returnsDs = ReturnsLocalDataSourceImpl(
      db,
      branch,
      tx,
      inventoryDs,
      lockService,
    );
    expensesDs = ExpensesLocalDataSourceImpl(db, branch, tx, lockService);
    purchasesDs = PurchasesLocalDataSourceImpl(db, branch, lockService);
  });

  tearDown(() async => db.close());

  Future<void> seedSale(String saleId, DateTime date, {int total = 40000}) async {
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: saleId,
            branchId: 'b1',
            shortRef: saleId.toUpperCase(),
            cashierId: 'u1',
            subtotal: total,
            discountType: 'none',
            total: total,
            paymentMethod: 'installment',
            date: date,
            createdAt: date,
            updatedAt: date,
          ),
        );
  }

  test('Scenario 1: Installments, Credit Score, Customer Update, CustomDate, Excess, Waiver, and WhatsApp', () async {
    // 1. Add new customer -> newCustomer
    final addRes = await customerRepo.addCustomer(
      CustomerEntity(
        id: 'cust_s1',
        name: 'عميل مبدئي',
        phone: '01011112222',
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    expect(addRes.isRight(), isTrue);
    final custId = (await customerRepo.getCustomers())
        .getOrElse(() => [])
        .single
        .id;

    final initScore = await installmentsFacade.getCustomerCreditAssessment(custId);
    expect(
      initScore.getOrElse(() => throw StateError('init')).tier,
      CustomerCreditTier.newCustomer,
    );

    // 2. Contract 1 + timely payment -> reliable
    await seedSale('sale_s1_a', DateTime(2026, 1, 1));
    final c1 = (await installmentsFacade.createContract(
      saleId: 'sale_s1_a',
      customerId: custId,
      totalPiasters: 40000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 4,
      startDate: DateTime(2026, 1, 1),
      pin: '1234',
    ))
        .getOrElse(() => throw StateError('c1'));

    await installmentsFacade.recordPayment(
      contractId: c1.id,
      amountPiasters: 10000,
      paymentMethod: 'cash',
      paidAt: DateTime(2026, 2, 1),
      pin: '1234',
    );
    final reliableScore = await installmentsFacade.getCustomerCreditAssessment(
      custId,
      now: DateTime(2026, 2, 15),
    );
    expect(
      reliableScore.getOrElse(() => throw StateError('rel')).tier,
      CustomerCreditTier.reliable,
    );

    // 3. Second overdue contract (>= 15 days) -> highRisk
    await seedSale('sale_s1_b', DateTime(2026, 1, 1));
    await installmentsFacade.createContract(
      saleId: 'sale_s1_b',
      customerId: custId,
      totalPiasters: 40000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 4,
      startDate: DateTime(2026, 1, 1),
      pin: '1234',
    );
    final highRisk = (await installmentsFacade.getCustomerCreditAssessment(
      custId,
      now: DateTime(2026, 2, 20),
    ))
        .getOrElse(() => throw StateError('hr'));
    expect(highRisk.tier, CustomerCreditTier.highRisk);
    expect(highRisk.maxOverdueDays, 19);
    expect(highRisk.currentOverdueAmountPiasters, 10000);

    // 4. Update customer name & phone
    final existingCust = (await customerRepo.getCustomerById(custId))
        .getOrElse(() => throw StateError('getCust'))!;
    await customerRepo.updateCustomer(
      existingCust.copyWith(name: 'طارق المعدل', phone: '01299998888'),
    );
    final updatedCust = (await customerRepo.getCustomerById(custId))
        .getOrElse(() => throw StateError('getCust2'))!;
    expect(updatedCust.name, 'طارق المعدل');
    expect(updatedCust.phone, '01299998888');

    // 5. Fresh contract: customDate + [EXCESS_TO_NEXT] + [WAIVER_FROM_LAST]
    await seedSale('sale_s1_c', DateTime(2026, 6, 1));
    final c3 = (await installmentsFacade.createContract(
      saleId: 'sale_s1_c',
      customerId: custId,
      totalPiasters: 40000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 4,
      startDate: DateTime(2026, 6, 1),
      pin: '1234',
    ))
        .getOrElse(() => throw StateError('c3'));

    await installmentsFacade.deferInstallment(
      contractId: c3.id,
      installmentNumber: 2,
      mode: InstallmentDeferralMode.customDate,
      reason: 'ظرف عائلي',
      pin: '1234',
      customDueDate: DateTime(2026, 10, 20),
    );
    await installmentsFacade.recordPayment(
      contractId: c3.id,
      amountPiasters: 15000,
      paymentMethod: 'cash',
      paidAt: DateTime(2026, 7, 1),
      notes: 'دفعة بزيادة [EXCESS_TO_NEXT]',
      pin: '1234',
    );
    await installmentsFacade.applyWaiverDiscount(
      contractId: c3.id,
      waiverPiasters: 5000,
      reason: 'خصم من آخر قسط [WAIVER_FROM_LAST]',
      pin: '1234',
    );

    final reloaded = (await installmentsFacade.getContract(c3.id))
        .getOrElse(() => throw StateError('reload c3'));
    final pays = (await installmentsFacade.listPayments(c3.id)).getOrElse(() => []);
    final built = InstallmentCalculator.buildScheduleWithReschedule(
      contract: reloaded,
      payments: pays,
    );
    final allocs = built.allocations;

    expect(allocs.length, 4);
    expect(allocs[0].isPaid, isTrue);
    expect(allocs[1].paidFromExcessPiasters, 5000);
    expect(allocs[1].remainingPiasters, 5000);
    expect(allocs[2].remainingPiasters, 10000);
    expect(allocs[3].entry.dueDate, DateTime(2026, 10, 20));
    expect(allocs[3].entry.isDeferred, isTrue);
    expect(allocs[3].entry.amountPiasters, 5000);
    expect(allocs[3].remainingPiasters, 5000);

    // 6. WhatsApp payment receipt & reminder with Egyptian terminology
    final receiptMsg = InstallmentWhatsAppHelper.buildPaymentReceiptMessage(
      customerName: updatedCust.name,
      paidAmountPiasters: 15000,
      remainingAfterPiasters: reloaded.remainingPiasters,
      nextDueDate: allocs[1].entry.dueDate,
      storeName: 'متجر بيعة',
    );
    expect(receiptMsg, contains('طارق المعدل'));
    expect(receiptMsg, contains('150.00 ج.م'));
    expect(receiptMsg, contains('200.00 ج.م'));

    final reminderMsg = InstallmentWhatsAppHelper.buildReminderMessage(
      storeName: 'متجر بيعة',
      customerName: updatedCust.name,
      dueAmountPiasters: 5000,
      totalContractObligationPiasters: 40000,
    );
    expect(reminderMsg, contains('الإجمالي بالتقسيط'));
    expect(reminderMsg, contains('400.00 ج.م'));
  });

  test('Scenario 2: PurchaseCostAlert, AnomalyRadarService, and AccountingPeriodLockService', () async {
    final now = DateTime(2026, 12, 2, 12, 0);

    // Seed category, product, variant, supplier, customer
    await db.into(db.categories).insert(
          CategoriesCompanion.insert(
            id: 'cat1',
            branchId: 'b1',
            name: 'ملابس',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.products).insert(
          ProductsCompanion.insert(
            id: 'prod1',
            branchId: 'b1',
            name: 'تيشيرت',
            categoryId: 'cat1',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.productVariants).insert(
          ProductVariantsCompanion.insert(
            id: 'var1',
            branchId: 'b1',
            productId: 'prod1',
            size: 'L',
            color: 'أبيض',
            sku: 'TSH-INT-1',
            quantity: const Value(20),
            costPrice: 10000,
            sellPrice: 15000,
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.suppliers).insert(
          SuppliersCompanion.insert(
            id: 'sup1',
            branchId: 'b1',
            name: 'مورد رئيسي',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: 'cust_s2',
            branchId: 'b1',
            name: 'عميل قديم',
            phone: '01033334444',
            createdAt: DateTime(2026, 10, 1),
            updatedAt: DateTime(2026, 10, 1),
          ),
        );

    // 1. PurchaseCostAlert + Purchase Invoice
    final costWarn = PurchaseCostAlert.evaluate(
      previousCostPiasters: 10000,
      newCostPiasters: 12000,
      currentSellPiasters: 15000,
    );
    expect(costWarn, isNotNull);
    expect(costWarn!.isLossRisk, isFalse);

    final lossWarn = PurchaseCostAlert.evaluate(
      previousCostPiasters: 10000,
      newCostPiasters: 16000,
      currentSellPiasters: 15000,
    );
    expect(lossWarn, isNotNull);
    expect(lossWarn!.isLossRisk, isTrue);

    await purchasesDs.createPurchaseInvoice(
      supplierId: 'sup1',
      purchaseDate: DateTime(2026, 12, 1),
      paidAmount: 0,
      items: const [
        PurchaseItemDraft(variantId: 'var1', qty: 2, costPrice: 12000),
      ],
      userId: 'u1',
    );

    // 2. AnomalyRadarService: shift shortage + negative inventory adjustment + large discount >= 25%
    await db.into(db.shifts).insert(
          ShiftsCompanion.insert(
            id: 'sh_int_1',
            branchId: 'b1',
            cashierId: 'u1',
            openingBalance: 10000,
            openedAt: now.subtract(const Duration(hours: 6)),
            closedAt: Value(now.subtract(const Duration(hours: 1))),
            expectedBalance: const Value(40000),
            countedBalance: const Value(25000),
            difference: const Value(-15000),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.inventoryLogs).insert(
          InventoryLogsCompanion.insert(
            id: 'adj_int_1',
            branchId: 'b1',
            variantId: 'var1',
            type: 'adjustment',
            qtyDelta: -4,
            refType: 'manual_adjustment',
            userId: 'u1',
            createdAt: now.subtract(const Duration(days: 1)),
          ),
        );
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: 'sale_disc_int',
            branchId: 'b1',
            shortRef: 'DISCINT1',
            cashierId: 'u1',
            subtotal: 100000,
            discountType: 'fixed',
            discountValue: const Value(30000),
            discountAmount: const Value(30000),
            total: 70000,
            paymentMethod: 'cash',
            date: now.subtract(const Duration(days: 2)),
            createdAt: now.subtract(const Duration(days: 2)),
            updatedAt: now.subtract(const Duration(days: 2)),
          ),
        );

    final alerts = await radarService.scanRecentAnomalies(days: 30, now: now);
    expect(alerts.any((a) => a.title.contains('عجز') && a.detail.contains('150.00')), isTrue);
    expect(alerts.any((a) => a.title.contains('تسويات مخزون بالنقص') && a.detail.contains('4 قطعة')), isTrue);
    expect(alerts.any((a) => a.title.contains('خصومات كبيرة') && a.detail.contains('300.00')), isTrue);

    // 3. AccountingPeriodLockService until 2026-11-30 (with no partner withdrawals in DB)
    await seedSale('sale_old_inst', DateTime(2026, 10, 1), total: 20000);
    final oldContract = (await installmentsFacade.createContract(
      saleId: 'sale_old_inst',
      customerId: 'cust_s2',
      totalPiasters: 20000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 2,
      startDate: DateTime(2026, 10, 1),
      pin: '1234',
    ))
        .getOrElse(() => throw StateError('oldContract'));

    await seedSale('sale_nov25', DateTime(2026, 11, 25), total: 15000);
    await db.into(db.saleItems).insert(
          SaleItemsCompanion.insert(
            id: 'si_nov25',
            branchId: 'b1',
            saleId: 'sale_nov25',
            variantId: 'var1',
            productName: 'تيشيرت',
            size: 'L',
            color: 'أبيض',
            qty: 1,
            priceSnapshot: 15000,
            costSnapshot: 10000,
            lineTotal: 15000,
            createdAt: DateTime(2026, 11, 25),
          ),
        );

    await lockService.setLockUntilDate(
      lockUntil: DateTime(2026, 11, 30),
      pin: '1234',
    );

    await expectLater(
      returnsDs.processReturn(
        saleId: 'sale_nov25',
        items: const [
          ReturnItemEntity(
            saleItemId: 'si_nov25',
            variantId: 'var1',
            productName: 'تيشيرت',
            size: 'L',
            color: 'أبيض',
            qty: 1,
            refundUnitPrice: 15000,
          ),
        ],
        reason: 'مرتجع داخل الفترة المغلقة',
        userId: 'u1',
      ),
      throwsA(isA<AccountingPeriodLockedException>()),
    );

    await expectLater(
      expensesDs.addExpense(
        category: 'كهرباء',
        amount: 5000,
        expenseDate: DateTime(2026, 11, 20),
        userId: 'u1',
      ),
      throwsA(isA<AccountingPeriodLockedException>()),
    );

    // Collecting installment payment on 2026-12-02 on old contract (2026-10-01) is ALLOWED
    final payRes = await installmentsFacade.recordPayment(
      contractId: oldContract.id,
      amountPiasters: 10000,
      paymentMethod: 'cash',
      paidAt: DateTime(2026, 12, 2),
      pin: '1234',
    );
    expect(payRes.isRight(), isTrue);
  });
}

