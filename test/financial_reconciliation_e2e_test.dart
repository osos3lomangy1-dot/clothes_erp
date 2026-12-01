import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/dashboard/data/datasources/dashboard_local_data_source.dart';
import 'package:clothes_erp/features/expenses/data/datasources/expenses_local_data_source.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/partners/data/datasources/partners_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/purchases/data/datasources/purchases_local_data_source.dart';
import 'package:clothes_erp/features/reports/data/datasources/reports_local_data_source.dart';
import 'package:clothes_erp/features/returns/data/datasources/returns_local_data_source.dart';
import 'package:clothes_erp/features/returns/domain/entities/return_item_entity.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAuth implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-rec',
        name: 'مدير المطابقة',
        email: 'rec@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'Cross-module financial reconciliation: Shift, Purchase, Cash+Installment Sale, Waiver, Return, Expense -> Dashboard == Reports == Partners',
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
        userId: 'admin-rec',
      );
      final pinService = ManagerPinService(db, tx, bp, auth, gate);
      await pinService.setPin(pin: '1234', userId: 'admin-rec');

      final invDs = InventoryLocalDataSource(db, bp, tx);
      final shiftDs = ShiftLocalDataSourceImpl(db, bp, tx, gate);
      final purchasesDs = PurchasesLocalDataSourceImpl(db, bp);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final returnsDs = ReturnsLocalDataSourceImpl(db, bp, tx, invDs);
      final expensesDs = ExpensesLocalDataSourceImpl(db, bp, tx);
      final installmentsFacade = InstallmentsFacadeImpl(
        db,
        tx,
        bp,
        auth,
        gate,
        pinService,
      );
      final dashboardDs = DashboardLocalDataSourceImpl(db);
      final reportsDs = ReportsLocalDataSourceImpl(db);
      final partnersDs = PartnersLocalDataSourceImpl(db);

      final now = DateTime.now();
      final branchId = await bp.getBranchId();

      // 1. Open Shift (1,000.00 EGP = 100,000 piasters)
      await shiftDs.setShiftsEnabled(true);
      final shift = await shiftDs.openShift(
        openingBalance: 100000,
        cashierId: 'admin-rec',
        cashierName: 'مدير المطابقة',
      );

      // 2. Seed category, product, variant (cost = 100 EGP, sell = 200 EGP, qty = 0), and customer
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-rec',
              branchId: branchId,
              name: 'رجالي',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-rec',
              branchId: branchId,
              name: 'بنطلون جينز',
              categoryId: 'cat-rec',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-rec',
              branchId: branchId,
              productId: 'prod-rec',
              sku: 'SKU-REC-1',
              color: 'أزرق',
              size: '32',
              costPrice: 10000,
              sellPrice: 20000,
              quantity: const Value(0),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-rec',
              branchId: branchId,
              name: 'عميل المطابقة',
              phone: '01000011122',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 3. Supplier + Purchase Invoice (5 units * 100 EGP = 500 EGP; paid 200 EGP) + extra 100 EGP payment
      final supplier = await purchasesDs.addSupplier(name: 'مورد الجينز');
      final purchase = await purchasesDs.createPurchaseInvoice(
        supplierId: supplier.id,
        purchaseDate: now,
        paidAmount: 20000,
        items: const [
          PurchaseItemDraft(variantId: 'var-rec', qty: 5, costPrice: 10000),
        ],
        userId: 'admin-rec',
      );
      await purchasesDs.addSupplierPayment(
        supplierId: supplier.id,
        purchaseId: purchase.id,
        amount: 10000,
        paymentDate: now,
        paymentMethod: 'cash',
        userId: 'admin-rec',
      );

      // 4. Cash Sale: 2 units * 200 EGP = 400 EGP (cost 200 EGP)
      final cashSaleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var-rec',
            'name': 'بنطلون جينز',
            'color': 'أزرق',
            'size': '32',
            'qty': 2,
            'price': 20000,
            'cost': 10000,
          },
        ],
        total: 40000,
        cashierId: 'admin-rec',
        shiftId: shift.id,
        paymentMethod: 'cash',
      );

      // 5. Installment Sale: 1 unit * 200 EGP = 200 EGP (cost 100 EGP)
      //    Down = 50 EGP, Interest = 20% fixed on 150 EGP (30 EGP) -> Remaining = 180 EGP
      //    Waiver = 30 EGP (non-cash) -> Remaining = 150 EGP
      //    Installment payment = 50 EGP cash -> Remaining = 100 EGP
      final instSaleId = await posDs.checkout(
        items: const [
          {
            'variantId': 'var-rec',
            'name': 'بنطلون جينز',
            'color': 'أزرق',
            'size': '32',
            'qty': 1,
            'price': 20000,
            'cost': 10000,
          },
        ],
        total: 20000,
        cashierId: 'admin-rec',
        customerId: 'cust-rec',
        shiftId: shift.id,
        paymentMethod: 'installment',
      );
      final contractRes = await installmentsFacade.createContract(
        saleId: instSaleId,
        customerId: 'cust-rec',
        totalPiasters: 20000,
        downPaymentPiasters: 5000,
        interestBp: 2000,
        interestModel: InstallmentInterestModel.percentTotal,
        durationMonths: 3,
        startDate: now,
        pin: '1234',
      );
      final contract = contractRes.getOrElse(() => throw Exception());
      expect(contract.remainingPiasters, 18000);

      final waivedRes = await installmentsFacade.applyWaiverDiscount(
        contractId: contract.id,
        waiverPiasters: 3000,
        reason: 'سماح مطابقة',
        pin: '1234',
      );
      expect(waivedRes.getOrElse(() => throw Exception()).remainingPiasters, 15000);

      await installmentsFacade.recordPayment(
        contractId: contract.id,
        amountPiasters: 5000,
        paymentMethod: 'cash',
        pin: '1234',
      );

      // 6. Partial Return: 1 unit from cashSaleId (refund 200 EGP, cost 100 EGP)
      final saleItems = await returnsDs.getSaleItems(cashSaleId);
      await returnsDs.processReturn(
        saleId: cashSaleId,
        items: [
          ReturnItemEntity(
            saleItemId: saleItems.first.id,
            variantId: 'var-rec',
            productName: 'بنطلون جينز',
            color: 'أزرق',
            size: '32',
            qty: 1,
            refundUnitPrice: 20000,
          ),
        ],
        reason: 'مقاس غير مناسب',
        userId: 'admin-rec',
      );

      // 7. Operating Expense: 50 EGP (5,000 piasters)
      await expensesDs.addExpense(
        category: 'كهرباء',
        amount: 5000,
        expenseDate: now,
        userId: 'admin-rec',
      );

      // 8. Close Shift and verify cash reconciliation
      final summary = await shiftDs.getShiftSummary(shift.id);
      final dashStats = await dashboardDs.getDashboardStats();
      final salesReport = await reportsDs.getSalesReport(
        startDate: now,
        endDate: now,
      );
      final profitSummary = await partnersDs.getProfitSummary(
        from: DateTime(now.year, now.month, now.day),
        to: DateTime(now.year, now.month, now.day, 23, 59, 59, 999),
      );

      // Cross-module exact piaster parity: Dashboard == Reports
      expect(dashStats.todaySales, salesReport.totalRevenue);
      expect(dashStats.todayCost, salesReport.totalCost);
      expect(dashStats.todayExpenses, 5000);
      expect(salesReport.totalExpenses, 5000);
      expect(profitSummary.totalExpenses, 5000);

      expect(
        dashStats.todayEstimatedNetProfit,
        salesReport.totalProfit - salesReport.totalExpenses,
      );

      // Note: PartnersLocalDataSource.getProfitSummary excludes installment sales
      // without adding realized installment collections, so its revenue equals
      // net cash sales (40,000 - 20,000 return = 20,000) and cost = 10,000.
      expect(profitSummary.totalRevenue, 20000);
      expect(profitSummary.totalCost, 10000);
      expect(profitSummary.netProfit, 5000); // (20,000 - 10,000) - 5,000

      // Supplier debt = 50,000 - 20,000 - 10,000 = 20,000
      final updatedSupplier = await purchasesDs.getSupplierById(supplier.id);
      expect(updatedSupplier!.balance, 20000);
      expect(dashStats.totalSupplierDebts, 20000);

      // Installment remaining = 18,000 - 3,000 (waiver) - 5,000 (cash) = 10,000
      final updatedContract =
          (await installmentsFacade.getContract(contract.id))
              .getOrElse(() => throw Exception());
      expect(updatedContract.remainingPiasters, 10000);
      expect(dashStats.totalInstallmentsOutstanding, 10000);

      // Shift drawer cash = liveDrawerCash on dashboard, and excludes 3,000 waiver!
      expect(dashStats.liveDrawerCash, summary.expectedCashInDrawer);
      final closed = await shiftDs.closeShift(
        countedBalance: summary.expectedCashInDrawer,
        shiftId: shift.id,
        userId: 'admin-rec',
      );
      expect(closed.difference, 0);

      // Stock: 0 + 5 (purchase) - 2 (cash) - 1 (installment) + 1 (return) = 3
      final finalVar = await (db.select(db.productVariants)
            ..where((v) => v.id.equals('var-rec')))
          .getSingle();
      expect(finalVar.quantity, 3);
    },
  );
}
