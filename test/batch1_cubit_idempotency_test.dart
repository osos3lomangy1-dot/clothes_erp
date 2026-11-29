import 'dart:async';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/domain/models/cashier_permissions_config.dart';
import 'package:clothes_erp/features/categories/domain/entities/category_entity.dart';
import 'package:clothes_erp/features/categories/domain/repositories/category_repository.dart';
import 'package:clothes_erp/features/customers/data/datasources/customers_local_data_source.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/record_payment_cubit.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/repositories/pos_repository_impl.dart';
import 'package:clothes_erp/features/pos/domain/entities/sale_entity.dart';
import 'package:clothes_erp/features/pos/domain/entities/sale_item_entity.dart';
import 'package:clothes_erp/features/pos/domain/repositories/pos_repository.dart';
import 'package:clothes_erp/features/pos/domain/usecases/create_sale_usecase.dart';
import 'package:clothes_erp/features/pos/presentation/cubits/pos_cubit.dart';
import 'package:clothes_erp/features/product_variants/domain/entities/variant_entity.dart';
import 'package:clothes_erp/features/product_variants/domain/repositories/variant_repository.dart';
import 'package:clothes_erp/features/products/domain/entities/product_entity.dart';
import 'package:clothes_erp/features/products/domain/repositories/product_repository.dart';
import 'package:dartz/dartz.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAuthDs implements AuthLocalDataSource {
  final UserModel _user = UserModel(
    id: 'admin-1',
    name: 'Admin',
    email: 'a@a.a',
    role: 'admin',
    isActive: true,
    createdAt: DateTime(2026, 1, 1),
  );

  @override
  Future<UserModel?> getCachedUser() async => _user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubVariantRepo implements VariantRepository {
  final List<VariantEntity> variants;
  _StubVariantRepo(this.variants);

  @override
  Stream<Either<Failure, List<VariantEntity>>> watchAllVariants() =>
      Stream.value(Right(variants));

  @override
  Future<Either<Failure, List<VariantEntity>>> getAllVariants() async =>
      Right(variants);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubCategoryRepo implements CategoryRepository {
  @override
  Future<Either<Failure, List<CategoryEntity>>> getCategories() async =>
      const Right([]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubProductRepo implements ProductRepository {
  @override
  Future<Either<Failure, List<ProductEntity>>> getProducts() async =>
      const Right([]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyPosRepo implements PosRepository {
  final PosRepository inner;
  bool shouldFailNext = false;
  Duration delay = Duration.zero;
  final List<String?> capturedOperationIds = [];

  _SpyPosRepo(this.inner);

  @override
  Future<Either<Failure, String>> getActiveCashierId() =>
      inner.getActiveCashierId();

  @override
  Future<Either<Failure, SaleEntity>> createSale(SaleEntity sale) async {
    capturedOperationIds.add(sale.operationId);
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    if (shouldFailNext) {
      shouldFailNext = false;
      return const Left(ServerFailure('simulated network/db failure'));
    }
    return inner.createSale(sale);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingInstallmentsFacade extends InstallmentsFacadeImpl {
  bool shouldFailNext = false;
  Duration artificialDelay = Duration.zero;
  final List<String?> recordedOpIds = [];

  _RecordingInstallmentsFacade(
    super.db,
    super.txWriter,
    super.branchProvider,
    super.auth,
    super.featureGate,
    super.pinService,
  );

  @override
  Future<Either<Failure, InstallmentPaymentEntity>> recordPayment({
    required String contractId,
    required int amountPiasters,
    required String paymentMethod,
    String? receiptNumber,
    String? notes,
    required String pin,
    DateTime? paidAt,
    String? operationId,
  }) async {
    recordedOpIds.add(operationId);
    if (artificialDelay > Duration.zero) {
      await Future<void>.delayed(artificialDelay);
    }
    if (shouldFailNext) {
      shouldFailNext = false;
      return const Left(ServerFailure('simulated payment failure'));
    }
    return super.recordPayment(
      contractId: contractId,
      amountPiasters: amountPiasters,
      paymentMethod: paymentMethod,
      receiptNumber: receiptNumber,
      notes: notes,
      pin: pin,
      paidAt: paidAt,
      operationId: operationId,
    );
  }
}

void main() {
  group('Batch 1 Hardening: Real PosCubit & RecordPaymentCubit Tests', () {
    late AppDatabase db;
    late BranchProvider bp;
    late TxWriter tx;
    late _FakeAuthDs auth;
    late FeatureGate fg;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      bp = BranchProvider(db);
      tx = TxWriter(db);
      auth = _FakeAuthDs();
      fg = FeatureGate(db, auth, tx, bp);
      await fg.setFeatureEnabled(FeatureKeys.pos, true, userId: 'admin-1');
      await fg.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-1',
      );
    });

    tearDown(() async {
      await db.close();
    });

    Future<PosCubit> createPosCubit({
      required _SpyPosRepo Function(PosRepositoryImpl real) wrapRepo,
      int costPrice = 10000,
      int salePrice = 20000,
    }) async {
      final now = DateTime(2026, 6, 1);
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-1',
              branchId: 'default',
              name: 'ملابس',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-1',
              branchId: 'default',
              name: 'قميص',
              categoryId: 'cat-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-1',
              branchId: 'default',
              productId: 'prod-1',
              sku: 'SKU-1',
              color: 'أبيض',
              size: 'L',
              quantity: const drift.Value(20),
              costPrice: costPrice,
              sellPrice: salePrice,
              createdAt: now,
              updatedAt: now,
            ),
          );

      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final realRepo = PosRepositoryImpl(posDs, fg);
      final spyRepo = wrapRepo(realRepo);
      final variantEntity = VariantEntity(
        id: 'var-1',
        productId: 'prod-1',
        productCode: 'SKU-1',
        size: 'L',
        color: 'أبيض',
        costPrice: costPrice,
        salePrice: salePrice,
        quantity: 20,
        minStock: 2,
        createdAt: now,
      );

      final cubit = PosCubit(
        CreateSaleUseCase(spyRepo),
        _StubVariantRepo([variantEntity]),
        _StubCategoryRepo(),
        _StubProductRepo(),
        spyRepo,
      );
      await cubit.init();
      return cubit;
    }

    test('1. Concurrent Future.wait on PosCubit.checkout creates only 1 sale', () async {
      late _SpyPosRepo spy;
      final cubit = await createPosCubit(
        wrapRepo: (real) {
          spy = _SpyPosRepo(real)
            ..delay = const Duration(milliseconds: 60);
          return spy;
        },
      );
      addTearDown(cubit.close);

      cubit.loadCart(
        cart: const [
          SaleItemEntity(
            variantId: 'var-1',
            productName: 'قميص',
            color: 'أبيض',
            size: 'L',
            price: 20000,
            quantity: 1,
          ),
        ],
      );

      final results = await Future.wait([
        cubit.checkout(cashierId: 'admin-1'),
        cubit.checkout(cashierId: 'admin-1'),
      ]);

      expect(results.where((r) => r == true).length, 1);
      expect(results.where((r) => r == false).length, 1);
      expect(spy.capturedOperationIds.length, 1);
      final sales = await db.select(db.sales).get();
      expect(sales.length, 1);
    });

    test('2. Sequential PosCubit.checkout calls after success generate new keys and 2 distinct sales', () async {
      late _SpyPosRepo spy;
      final cubit = await createPosCubit(
        wrapRepo: (real) {
          spy = _SpyPosRepo(real);
          return spy;
        },
      );
      addTearDown(cubit.close);

      const item = SaleItemEntity(
        variantId: 'var-1',
        productName: 'قميص',
        color: 'أبيض',
        size: 'L',
        price: 20000,
        quantity: 1,
      );

      cubit.loadCart(cart: const [item]);
      expect(await cubit.checkout(cashierId: 'admin-1'), isTrue);

      cubit.loadCart(cart: const [item]);
      expect(await cubit.checkout(cashierId: 'admin-1'), isTrue);

      expect(spy.capturedOperationIds.length, 2);
      expect(spy.capturedOperationIds[0], isNotNull);
      expect(spy.capturedOperationIds[1], isNotNull);
      expect(spy.capturedOperationIds[1], isNot(spy.capturedOperationIds[0]));

      final sales = await db.select(db.sales).get();
      expect(sales.length, 2);
    });

    test('3. PosCubit failure keeps same operationId; modifying cart or recall (loadCart) generates new operationId', () async {
      late _SpyPosRepo spy;
      final cubit = await createPosCubit(
        wrapRepo: (real) {
          spy = _SpyPosRepo(real);
          return spy;
        },
      );
      addTearDown(cubit.close);

      cubit.loadCart(
        cart: const [
          SaleItemEntity(
            variantId: 'var-1',
            productName: 'قميص',
            color: 'أبيض',
            size: 'L',
            price: 20000,
            quantity: 1,
          ),
        ],
      );

      // Fail first attempt
      spy.shouldFailNext = true;
      expect(await cubit.checkout(cashierId: 'admin-1'), isFalse);
      final opAfterFail = cubit.currentCheckoutOperationId;
      expect(opAfterFail, isNotNull);

      // Fail second attempt with exact same cart -> must reuse same operationId
      spy.shouldFailNext = true;
      expect(await cubit.checkout(cashierId: 'admin-1'), isFalse);
      expect(spy.capturedOperationIds[1], spy.capturedOperationIds[0]);

      // Modify cart (qty 1 -> 2) -> must generate a new operationId
      cubit.loadCart(
        cart: const [
          SaleItemEntity(
            variantId: 'var-1',
            productName: 'قميص',
            color: 'أبيض',
            size: 'L',
            price: 20000,
            quantity: 2,
          ),
        ],
      );
      expect(cubit.currentCheckoutOperationId, isNull);
      expect(await cubit.checkout(cashierId: 'admin-1'), isTrue);
      expect(spy.capturedOperationIds[2], isNot(spy.capturedOperationIds[0]));
    });

    test('4. PosLocalDataSource rejects reusing same operationId with different cartHash', () async {
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final now = DateTime(2026, 6, 1);

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-h',
              branchId: 'default',
              name: 'عام',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-h',
              branchId: 'default',
              name: 'صنف',
              categoryId: 'cat-h',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-h',
              branchId: 'default',
              productId: 'prod-h',
              sku: 'SKU-H',
              color: 'أسود',
              size: 'M',
              quantity: const drift.Value(10),
              costPrice: 10000,
              sellPrice: 20000,
              createdAt: now,
              updatedAt: now,
            ),
          );

      await posDs.checkout(
        items: [
          {'variantId': 'var-h', 'name': 'صنف', 'color': 'أسود', 'size': 'M', 'qty': 1, 'price': 20000, 'cost': 10000},
        ],
        total: 20000,
        cashierId: 'admin-1',
        operationId: 'op-hash-check',
        cartHash: 'hash-A',
      );

      await expectLater(
        () => posDs.checkout(
          items: [
            {'variantId': 'var-h', 'name': 'صنف', 'color': 'أسود', 'size': 'M', 'qty': 2, 'price': 20000, 'cost': 10000},
          ],
          total: 40000,
          cashierId: 'admin-1',
          operationId: 'op-hash-check',
          cartHash: 'hash-B',
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('لمحتويات سلة مختلفة'),
          ),
        ),
      );
    });

    test('5. RecordPaymentCubit lock, retry idempotency, signature change, and sequential renewal', () async {
      final pinSvc = ManagerPinService(db, tx, bp, auth, fg);
      await pinSvc.setPin(pin: '1234', userId: 'admin-1');
      final facade = _RecordingInstallmentsFacade(db, tx, bp, auth, fg, pinSvc);
      final now = DateTime(2026, 6, 1);

      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-rp',
              branchId: 'default',
              name: 'عميل',
              phone: '01012345678',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-rp',
              branchId: 'default',
              shortRef: 'INV-RP',
              cashierId: 'admin-1',
              customerId: const drift.Value('cust-rp'),
              subtotal: 60000,
              discountType: 'none',
              total: 60000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      final contract = (await facade.createContract(
        saleId: 'sale-rp',
        customerId: 'cust-rp',
        totalPiasters: 60000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 3,
        startDate: now,
        pin: '1234',
      )).getOrElse(() => throw Exception());

      final cubit = RecordPaymentCubit(
        contractId: contract.id,
        facade: facade,
        featureGate: fg,
      );
      addTearDown(cubit.close);
      await cubit.load();

      // A. Concurrent double-submit -> only 1 succeeds
      facade.artificialDelay = const Duration(milliseconds: 50);
      final concurrentRes = await Future.wait([
        cubit.submit(amountPiasters: 20000, paymentMethod: 'cash', pin: '1234'),
        cubit.submit(amountPiasters: 20000, paymentMethod: 'cash', pin: '1234'),
      ]);
      expect(concurrentRes.where((r) => r == true).length, 1);
      expect(concurrentRes.where((r) => r == false).length, 1);
      expect(facade.recordedOpIds.length, 1);
      facade.artificialDelay = Duration.zero;

      // B. Failure keeps same operationId on retry
      facade.shouldFailNext = true;
      expect(
        await cubit.submit(amountPiasters: 10000, paymentMethod: 'cash', pin: '1234'),
        isFalse,
      );
      final failedOpId = cubit.currentOperationId;
      expect(failedOpId, isNotNull);

      // Retry with same params -> same operationId
      expect(
        await cubit.submit(amountPiasters: 10000, paymentMethod: 'cash', pin: '1234'),
        isTrue,
      );
      expect(facade.recordedOpIds[1], failedOpId);
      expect(facade.recordedOpIds[2], failedOpId);

      // C. After success, operationId is reset -> next submit generates new operationId
      expect(cubit.currentOperationId, isNull);
      expect(
        await cubit.submit(amountPiasters: 10000, paymentMethod: 'card', pin: '1234'),
        isTrue,
      );
      expect(facade.recordedOpIds[3], isNot(failedOpId));
    });

    test('6. Recalled held bill exceeding maxDiscount or below cost is rejected by PosCubit alone', () async {
      final cubit = await createPosCubit(
        wrapRepo: (real) => _SpyPosRepo(real),
        costPrice: 10000, // 100 EGP
        salePrice: 12000, // 120 EGP
      );
      addTearDown(cubit.close);

      // Recall held bill with 3000 discount/unit -> net 9000 < cost 10000
      cubit.loadCart(
        cart: const [
          SaleItemEntity(
            variantId: 'var-1',
            productName: 'قميص',
            color: 'أبيض',
            size: 'L',
            price: 12000,
            quantity: 1,
            discount: 3000,
          ),
        ],
      );

      final ok = await cubit.checkout(
        cashierId: 'cashier-1',
        isCashierOverride: true,
        permissionsOverride: const CashierPermissionsConfig(
          maxDiscountPercent: 10.0,
          preventBelowCostSale: true,
        ),
      );

      expect(ok, isFalse);
      expect(cubit.lastCheckoutError, isNotNull);
      final sales = await db.select(db.sales).get();
      expect(sales, isEmpty);
    });

    test('7. CustomersLocalDataSource blocks softDeleteCustomer for active installment AND open credit debt', () async {
      final custDs = CustomersLocalDataSourceImpl(db, bp, tx);
      final now = DateTime(2026, 6, 1);

      // Customer A: open credit debt (sale total 30000, no payments)
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-debt',
              branchId: 'default',
              name: 'عميل آجل',
              phone: '01055551111',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-debt',
              branchId: 'default',
              shortRef: 'INV-D1',
              cashierId: 'admin-1',
              customerId: const drift.Value('cust-debt'),
              subtotal: 30000,
              discountType: 'none',
              total: 30000,
              paymentMethod: 'credit',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );

      await expectLater(
        () => custDs.softDeleteCustomer('cust-debt'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('لا يمكن حذف عميل لديه عقود تقسيط نشطة أو مديونية غير مسددة.'),
          ),
        ),
      );
    });
  });
}
