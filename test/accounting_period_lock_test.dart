import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/accounting_period_lock_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/expenses/data/datasources/expenses_local_data_source.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/partners/data/datasources/partners_local_data_source.dart';
import 'package:clothes_erp/features/partners/domain/entities/partner_entity.dart';
import 'package:clothes_erp/features/purchases/data/datasources/purchases_local_data_source.dart';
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
  late InventoryLocalDataSource inventoryDs;
  late ReturnsLocalDataSourceImpl returnsDs;
  late ExpensesLocalDataSourceImpl expensesDs;
  late PurchasesLocalDataSourceImpl purchasesDs;
  late PartnersLocalDataSourceImpl partnersDs;
  late InstallmentsFacadeImpl installmentsFacade;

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
    partnersDs = PartnersLocalDataSourceImpl(db, lockService);
    installmentsFacade = InstallmentsFacadeImpl(
      db,
      tx,
      branch,
      auth,
      gate,
      pinService,
    );

    // Seed product + variant + supplier + customer
    await db.into(db.categories).insert(
          CategoriesCompanion.insert(
            id: 'cat1',
            branchId: 'b1',
            name: 'عام',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
    await db.into(db.products).insert(
          ProductsCompanion.insert(
            id: 'prod1',
            branchId: 'b1',
            name: 'منتج اختبار',
            categoryId: 'cat1',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
    await db.into(db.productVariants).insert(
          ProductVariantsCompanion.insert(
            id: 'var1',
            branchId: 'b1',
            productId: 'prod1',
            size: 'L',
            color: 'أسود',
            sku: 'SKU-LOCK-1',
            quantity: const Value(20),
            costPrice: 5000,
            sellPrice: 10000,
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
    await db.into(db.suppliers).insert(
          SuppliersCompanion.insert(
            id: 'sup1',
            branchId: 'b1',
            name: 'مورد اختبار',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
    await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: 'cust1',
            branchId: 'b1',
            name: 'عميل تقسيط',
            phone: '01000000009',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
  });

  tearDown(() async => db.close());

  Future<void> seedSale(String saleId, DateTime createdAt) async {
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: saleId,
            branchId: 'b1',
            shortRef: saleId.toUpperCase(),
            cashierId: 'u1',
            subtotal: 10000,
            discountType: 'none',
            total: 10000,
            paymentMethod: 'cash',
            date: createdAt,
            createdAt: createdAt,
            updatedAt: createdAt,
          ),
        );
    await db.into(db.saleItems).insert(
          SaleItemsCompanion.insert(
            id: 'si_$saleId',
            branchId: 'b1',
            saleId: saleId,
            variantId: 'var1',
            productName: 'منتج اختبار',
            size: 'L',
            color: 'أسود',
            qty: 1,
            priceSnapshot: 10000,
            costSnapshot: 5000,
            lineTotal: 10000,
            createdAt: createdAt,
          ),
        );
  }

  test('default state is open (null) with zero impact on operations', () async {
    expect(await lockService.getLockUntilDate(), isNull);

    await expensesDs.addExpense(
      category: 'كهرباء',
      amount: 10000,
      expenseDate: DateTime(2026, 11, 20),
      userId: 'u1',
    );
    await seedSale('s_open', DateTime(2026, 11, 25));
    await returnsDs.processReturn(
      saleId: 's_open',
      items: const [
        ReturnItemEntity(
          saleItemId: 'si_s_open',
          variantId: 'var1',
          productName: 'منتج اختبار',
          size: 'L',
          color: 'أسود',
          qty: 1,
          refundUnitPrice: 10000,
        ),
      ],
      reason: 'مرتجع عادي',
      userId: 'u1',
    );
    final returnsList = await db.select(db.returns).get();
    expect(returnsList.length, 1);
  });

  test(
    'locks returns, expenses, purchases, and partner withdrawals <= 2026-11-30 without partner withdrawals in DB, while allowing 2026-12-02 returns & installment payments on old contracts',
    () async {
      // Seed partner WITHOUT any prior withdrawals in DB
      await partnersDs.savePartner(
        PartnerEntity(
          id: 'p1',
          name: 'شريك أول',
          percentage: 50,
          capital: 100000,
          createdAt: DateTime(2026, 1, 1),
        ),
      );

      // Seed old sale & installment contract from 2026-10-01 BEFORE locking
      await seedSale('s_inst_old', DateTime(2026, 10, 1));
      final oldContractRes = await installmentsFacade.createContract(
        saleId: 's_inst_old',
        customerId: 'cust1',
        totalPiasters: 10000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: DateTime(2026, 10, 1),
        pin: '1234',
      );
      final oldContract = oldContractRes.getOrElse(() => throw StateError('c'));

      // Seed sale inside future locked period (2026-11-25)
      await seedSale('s_locked', DateTime(2026, 11, 25));

      // Lock accounting period until 2026-11-30
      await lockService.setLockUntilDate(
        lockUntil: DateTime(2026, 11, 30),
        pin: '1234',
      );
      expect(await lockService.getLockUntilDate(), DateTime(2026, 11, 30));

      // 1. Return of 2026-11-25 sale is BLOCKED
      await expectLater(
        returnsDs.processReturn(
          saleId: 's_locked',
          items: const [
            ReturnItemEntity(
              saleItemId: 'si_s_locked',
              variantId: 'var1',
              productName: 'منتج اختبار',
              size: 'L',
              color: 'أسود',
              qty: 1,
              refundUnitPrice: 10000,
            ),
          ],
          reason: 'محاولة إرجاع داخل الفترة المغلقة',
          userId: 'u1',
        ),
        throwsA(isA<AccountingPeriodLockedException>()),
      );

      // 2. Expense dated 2026-11-20 is BLOCKED
      await expectLater(
        expensesDs.addExpense(
          category: 'إيجار',
          amount: 5000,
          expenseDate: DateTime(2026, 11, 20),
          userId: 'u1',
        ),
        throwsA(isA<AccountingPeriodLockedException>()),
      );

      // 3. Purchase invoice dated 2026-11-30 (boundary <=) is BLOCKED
      await expectLater(
        purchasesDs.createPurchaseInvoice(
          supplierId: 'sup1',
          purchaseDate: DateTime(2026, 11, 30),
          paidAmount: 0,
          items: const [
            PurchaseItemDraft(variantId: 'var1', qty: 2, costPrice: 5000),
          ],
          userId: 'u1',
        ),
        throwsA(isA<AccountingPeriodLockedException>()),
      );

      // 4. Partner withdrawal dated 2026-11-30 is BLOCKED
      await expectLater(
        partnersDs.savePartner(
          PartnerEntity(
            id: 'p1',
            name: 'شريك أول',
            percentage: 50,
            capital: 100000,
            createdAt: DateTime(2026, 1, 1),
            withdrawals: [
              PartnerWithdrawal(
                id: 'w1',
                amount: 2000,
                date: DateTime(2026, 11, 30),
                type: 'profit',
              ),
            ],
          ),
        ),
        throwsA(isA<AccountingPeriodLockedException>()),
      );

      // 5. Sale & Return dated 2026-12-02 is ALLOWED
      await seedSale('s_after', DateTime(2026, 12, 2));
      await returnsDs.processReturn(
        saleId: 's_after',
        items: const [
          ReturnItemEntity(
            saleItemId: 'si_s_after',
            variantId: 'var1',
            productName: 'منتج اختبار',
            size: 'L',
            color: 'أسود',
            qty: 1,
            refundUnitPrice: 10000,
          ),
        ],
        reason: 'مرتجع بعد الإقفال',
        userId: 'u1',
      );

      // 6. Installment payment dated 2026-12-02 on old contract (2026-10-01) is ALLOWED
      final payRes = await installmentsFacade.recordPayment(
        contractId: oldContract.id,
        amountPiasters: 5000,
        paymentMethod: 'cash',
        paidAt: DateTime(2026, 12, 2),
        pin: '1234',
      );
      expect(payRes.isRight(), isTrue);
    },
  );
}
