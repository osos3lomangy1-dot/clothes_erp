import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/partners/data/datasources/partners_local_data_source.dart';
import 'package:clothes_erp/features/partners/data/repositories/partner_repository_impl.dart';
import 'package:clothes_erp/features/partners/domain/entities/partner_entity.dart';
import 'package:clothes_erp/features/partners/domain/repositories/partner_repository.dart';
import 'package:clothes_erp/features/partners/presentation/cubits/partners_cubit.dart';
import 'package:clothes_erp/features/partners/presentation/screens/partners_screen.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

class _FakeFeatureGate implements FeatureGate {
  final bool installmentsEnabled;
  _FakeFeatureGate({this.installmentsEnabled = true});

  @override
  Future<bool> isEnabled(String key) async =>
      key == FeatureKeys.installments ? installmentsEnabled : true;

  @override
  Stream<Map<String, bool>> watchFeatures() =>
      Stream.value({FeatureKeys.installments: installmentsEnabled});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late PartnersLocalDataSourceImpl ds;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    ds = PartnersLocalDataSourceImpl(db);

    final now = DateTime(2026, 12, 1, 12, 0);
    await db.into(db.users).insert(
          UsersCompanion.insert(
            id: 'u1',
            branchId: 'b1',
            username: 'admin_test',
            displayName: 'أدمن',
            role: 'admin',
            passwordHash: 'hash',
            passwordSalt: 'salt',
            createdAt: now,
            updatedAt: now,
          ),
        );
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
            id: 'p1',
            branchId: 'b1',
            name: 'جاكيت',
            categoryId: 'cat1',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.productVariants).insert(
          ProductVariantsCompanion.insert(
            id: 'v1',
            branchId: 'b1',
            productId: 'p1',
            sku: 'SKU-1',
            color: 'أسود',
            size: 'L',
            quantity: const Value(5),
            costPrice: 6000, // 60.00 EGP
            sellPrice: 10000, // 100.00 EGP
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: 'c1',
            branchId: 'b1',
            name: 'عميل تقسيط',
            phone: '01000000001',
            createdAt: now,
            updatedAt: now,
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertSaleWithItem({
    required String saleId,
    required String shortRef,
    required DateTime now,
    required String paymentMethod,
    required int total,
    required int qty,
    required int unitPrice,
    required int costSnapshot,
  }) async {
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: saleId,
            branchId: 'b1',
            shortRef: shortRef,
            cashierId: 'u1',
            customerId: const Value('c1'),
            subtotal: total,
            discountType: 'none',
            total: total,
            paymentMethod: paymentMethod,
            date: now,
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.saleItems).insert(
          SaleItemsCompanion.insert(
            id: 'si_$saleId',
            branchId: 'b1',
            saleId: saleId,
            variantId: 'v1',
            productName: 'جاكيت',
            color: 'أسود',
            size: 'L',
            qty: qty,
            priceSnapshot: unitPrice,
            costSnapshot: costSnapshot,
            lineTotal: total,
            createdAt: now,
          ),
        );
  }

  test(
    'getProfitSummary preserves default conservative behavior and calculates proportional new installment profit + legal_case + written_off + legacy',
    () async {
      final now = DateTime(2026, 12, 1, 14, 0);

      // 1) Normal cash sale: revenue 20,000, cost 12,000 => profit 8,000
      await insertSaleWithItem(
        saleId: 'sale_cash',
        shortRef: 'INV-CASH-1',
        now: now,
        paymentMethod: 'cash',
        total: 20000,
        qty: 2,
        unitPrice: 10000,
        costSnapshot: 6000,
      );

      // Operating expense: 1,000
      await db.into(db.expenses).insert(
            ExpensesCompanion.insert(
              id: 'exp_1',
              branchId: 'b1',
              category: 'إيجار',
              amount: 1000,
              expenseDate: now,
              userId: 'u1',
              kind: const Value('operating'),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 2) New installment contract (active): total 10,000, cost 6,000 (total profit 4,000)
      // Collected: down 2,000 + payment 3,000 = 5,000 (50% => +2,000 profit)
      await insertSaleWithItem(
        saleId: 'sale_inst_1',
        shortRef: 'INV-INST-1',
        now: now,
        paymentMethod: 'installment',
        total: 10000,
        qty: 1,
        unitPrice: 10000,
        costSnapshot: 6000,
      );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_new',
              branchId: 'b1',
              saleId: 'sale_inst_1',
              customerId: 'c1',
              totalPiasters: 10000,
              downPaymentPiasters: const Value(2000),
              principalPiasters: 8000,
              interestBp: 0,
              monthlyAmountPiasters: 4000,
              remainingPiasters: 5000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('active'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'pay_new_1',
              branchId: 'b1',
              customerInstallmentId: 'ci_new',
              amountPiasters: 3000,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 3) legal_case contract with 0 collected => 0 profit
      await insertSaleWithItem(
        saleId: 'sale_legal',
        shortRef: 'INV-LEGAL-1',
        now: now,
        paymentMethod: 'installment',
        total: 10000,
        qty: 1,
        unitPrice: 10000,
        costSnapshot: 6000,
      );
      await db.customStatement('PRAGMA ignore_check_constraints = ON;');
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_legal',
              branchId: 'b1',
              saleId: 'sale_legal',
              customerId: 'c1',
              totalPiasters: 10000,
              downPaymentPiasters: const Value(0),
              principalPiasters: 10000,
              interestBp: 0,
              monthlyAmountPiasters: 5000,
              remainingPiasters: 10000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('legal_case'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // 4) written_off contract: cost 6,000, collected 1,500 => actual loss -4,500
      await insertSaleWithItem(
        saleId: 'sale_bad',
        shortRef: 'INV-BAD-1',
        now: now,
        paymentMethod: 'installment',
        total: 10000,
        qty: 1,
        unitPrice: 10000,
        costSnapshot: 6000,
      );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_bad',
              branchId: 'b1',
              saleId: 'sale_bad',
              customerId: 'c1',
              totalPiasters: 10000,
              downPaymentPiasters: const Value(1500),
              principalPiasters: 8500,
              interestBp: 0,
              monthlyAmountPiasters: 4250,
              remainingPiasters: 8500,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('written_off'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.customStatement('PRAGMA ignore_check_constraints = OFF;');

      // 5) Legacy MIGRATION contract (no SaleItems) with payment 2,500 => only in legacyInstallmentCollections
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_legacy',
              branchId: 'b1',
              saleId: 'MIGRATION-LEGACY-1',
              customerId: 'c1',
              totalPiasters: 8000,
              downPaymentPiasters: const Value(0),
              principalPiasters: 8000,
              interestBp: 0,
              monthlyAmountPiasters: 2500,
              remainingPiasters: 5500,
              durationMonths: 4,
              startDate: now,
              endDate: now.add(const Duration(days: 120)),
              status: const Value('active'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'pay_legacy_1',
              branchId: 'b1',
              customerInstallmentId: 'ci_legacy',
              amountPiasters: 2500,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Conservative mode (default): netProfit = 20,000 - 12,000 - 1,000 = 7,000
      final conservative = await ds.getProfitSummary();
      expect(conservative.totalRevenue, 20000);
      expect(conservative.totalCost, 12000);
      expect(conservative.totalExpenses, 1000);
      expect(conservative.installmentCollectedProfit, 0);
      expect(conservative.netProfit, 7000);
      expect(conservative.legacyInstallmentCollections, 2500);

      // With collected installments: +2,000 (ci_new) + 0 (ci_legal) - 4,500 (ci_bad) = -2,500
      final inclusive = await ds.getProfitSummary(
        includeCollectedInstallments: true,
      );
      expect(inclusive.installmentCollectedProfit, -2500);
      expect(inclusive.netProfit, 7000 - 2500);
      expect(inclusive.legacyInstallmentCollections, 2500);
    },
  );

  test(
    'computeStoreCapitalSnapshot computes inventory + active installments + treasury - suppliers and separates legal_case',
    () async {
      final now = DateTime(2026, 12, 1, 15, 0);
      final sec = now.millisecondsSinceEpoch ~/ 1000;

      // Inventory from setUp: 5 * 6,000 = 30,000
      // Active installment remaining: 5,000
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_active',
              branchId: 'b1',
              saleId: 's_a',
              customerId: 'c1',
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
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      // Legal case remaining: 7,000 (kept separate)
      await db.customStatement('PRAGMA ignore_check_constraints = ON;');
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_legal_2',
              branchId: 'b1',
              saleId: 's_l',
              customerId: 'c1',
              totalPiasters: 7000,
              downPaymentPiasters: const Value(0),
              principalPiasters: 7000,
              interestBp: 0,
              monthlyAmountPiasters: 3500,
              remainingPiasters: 7000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('legal_case'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      // Written off remaining: 9,000 (excluded completely)
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'ci_wo_2',
              branchId: 'b1',
              saleId: 's_w',
              customerId: 'c1',
              totalPiasters: 9000,
              downPaymentPiasters: const Value(0),
              principalPiasters: 9000,
              interestBp: 0,
              monthlyAmountPiasters: 4500,
              remainingPiasters: 9000,
              durationMonths: 2,
              startDate: now,
              endDate: now.add(const Duration(days: 60)),
              status: const Value('written_off'),
              createdBy: 'u1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.customStatement('PRAGMA ignore_check_constraints = OFF;');

      // Cash movements: +10,000 in, -3,000 out => net 7,000
      await db.into(db.cashMovements).insert(
            CashMovementsCompanion.insert(
              id: 'cm1',
              branchId: 'b1',
              type: 'sale',
              method: 'cash',
              direction: 'in',
              amountPiasters: 10000,
              createdAt: sec,
              updatedAt: sec,
            ),
          );
      await db.into(db.cashMovements).insert(
            CashMovementsCompanion.insert(
              id: 'cm2',
              branchId: 'b1',
              type: 'expense',
              method: 'cash',
              direction: 'out',
              amountPiasters: 3000,
              createdAt: sec,
              updatedAt: sec,
            ),
          );

      // Supplier balance: 4,000
      await db.into(db.suppliers).insert(
            SuppliersCompanion.insert(
              id: 'sup1',
              branchId: 'b1',
              name: 'مورد 1',
              balance: const Value(4000),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final snap = await ds.computeStoreCapitalSnapshot();
      expect(snap.inventoryCostValue, 30000);
      expect(snap.activeInstallmentsRemaining, 5000);
      expect(snap.legalCaseInstallmentsRemaining, 7000);
      expect(snap.cashTreasuryNet, 7000);
      expect(snap.suppliersBalance, 4000);
      // Excluding legal cases: 30000 + 5000 + 7000 - 4000 = 38000
      expect(snap.totalCapital(withLegalCases: false), 38000);
      // Including legal cases: 38000 + 7000 = 45000
      expect(snap.totalCapital(withLegalCases: true), 45000);

      await ds.saveCapitalSnapshot(snap);
      final loaded = await ds.getSavedCapitalSnapshot();
      expect(loaded, isNotNull);
      expect(loaded!.totalCapital(withLegalCases: false), 38000);
    },
  );

  testWidgets(
    'PartnersScreen renders 2 tabs, moves capital snapshot card to Tab 2, and persists includeCollectedInstallments preference',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final sl = GetIt.instance;
      await sl.reset();
      addTearDown(sl.reset);

      final repo = PartnerRepositoryImpl(ds, _FakeFeatureGate());
      sl.registerSingleton<PartnerRepository>(repo);
      sl.registerFactory<PartnersCubit>(() => PartnersCubit(repo));

      await ds.savePartner(
        PartnerEntity(
          id: 'p_ui_1',
          name: 'شريك الاختبار',
          percentage: 50,
          capital: 1000000,
          createdAt: DateTime(2026, 12, 1),
        ),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PartnersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both tabs exist; Tab 1 is visible and capital card is in Tab 2
      expect(find.byKey(const Key('partners_tab_distribution')), findsOneWidget);
      expect(find.byKey(const Key('partners_tab_capital')), findsOneWidget);
      expect(find.text('شريك الاختبار'), findsOneWidget);
      expect(find.byKey(const Key('partner_actions_menu_p_ui_1')), findsOneWidget);
      expect(find.byKey(const Key('store_capital_snapshot_card')), findsNothing);

      // Toggle profit mode to includeCollectedInstallments = true & verify persistence
      await tester.tap(find.byKey(const Key('profit_mode_installments_chip')));
      await tester.pumpAndSettle();
      expect(await ds.getIncludeInstallmentProfitSetting(), isTrue);

      // Switch to Tab 2 and verify store capital snapshot card is shown
      await tester.tap(find.byKey(const Key('partners_tab_capital')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('store_capital_snapshot_card')), findsOneWidget);
      expect(find.text('صورة رأس مال المحل الإجمالي'), findsOneWidget);

      // Re-mount fresh PartnersScreen & PartnersCubit -> persisted preference loads as true
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: PartnersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chip = tester.widget<ChoiceChip>(
        find.byKey(const Key('profit_mode_installments_chip')),
      );
      expect(chip.selected, isTrue);
    },
  );

  testWidgets(
    'PartnersScreen hides installment profit strip and details card when feature.installments is disabled in FeatureGate',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final sl = GetIt.instance;
      await sl.reset();
      addTearDown(sl.reset);

      final disabledGate = _FakeFeatureGate(installmentsEnabled: false);
      sl.registerSingleton<FeatureGate>(disabledGate);
      final repo = PartnerRepositoryImpl(ds, disabledGate);
      sl.registerSingleton<PartnerRepository>(repo);
      sl.registerFactory<PartnersCubit>(() => PartnersCubit(repo));

      await ds.savePartner(
        PartnerEntity(
          id: 'p_ui_2',
          name: 'شريك بدون تقسيط',
          percentage: 100,
          capital: 500000,
          createdAt: DateTime(2026, 12, 1),
        ),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PartnersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('وضع ربح التقسيط:'), findsNothing);
      expect(find.byKey(const Key('profit_mode_installments_chip')), findsNothing);
      expect(find.byKey(const Key('profit_mode_conservative_chip')), findsNothing);

      await tester.tap(find.byKey(const Key('partners_tab_capital')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('store_capital_snapshot_card')), findsOneWidget);
      expect(
        find.text('تفاصيل أرباح وتحصيلات التقسيط في الفترة'),
        findsNothing,
      );
    },
  );
}
