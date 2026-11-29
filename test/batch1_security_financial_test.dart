import 'dart:convert';
import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/categories/data/datasources/category_local_data_source.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/pos/data/datasources/pos_local_data_source.dart';
import 'package:clothes_erp/features/pos/domain/entities/payment_split.dart';
import 'package:clothes_erp/features/pos/domain/entities/sale_item_entity.dart';
import 'package:clothes_erp/features/pos/domain/services/pos_discount_guard.dart';
import 'package:clothes_erp/features/products/data/datasources/product_local_data_source.dart';
import 'package:clothes_erp/features/purchases/data/datasources/purchases_local_data_source.dart';
import 'package:clothes_erp/features/returns/data/datasources/returns_local_data_source.dart';
import 'package:clothes_erp/features/returns/domain/entities/return_item_entity.dart';
import 'package:crypto/crypto.dart' as crypto;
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

void main() {
  group('1. AppUpdateService SHA-256 Flexible Verification', () {
    test('matching SHA-256 succeeds and returns downloaded file path', () async {
      final dir = await Directory.systemTemp.createTemp('bay3ah_sha_ok_');
      addTearDown(() => dir.delete(recursive: true));

      final payload = utf8.encode('valid-installer-binary-content');
      final expectedSha = crypto.sha256.convert(payload).toString().toLowerCase();

      final path = await AppUpdateService.downloadUpdate(
        'https://example.com/Bay3ahERP_Setup_v1.0.8.exe',
        expectedSha256: '  ${expectedSha.toUpperCase()}  ',
        targetVersion: '1.0.8',
        supportDirectory: dir,
        fileDownloader: (_, savePath) async {
          await File(savePath).writeAsBytes(payload);
        },
      );

      expect(File(path).existsSync(), isTrue);
    });

    test('mismatched SHA-256 deletes file, retries 3 times, then rejects', () async {
      final dir = await Directory.systemTemp.createTemp('bay3ah_sha_bad_');
      addTearDown(() => dir.delete(recursive: true));

      var attempts = 0;
      await expectLater(
        () => AppUpdateService.downloadUpdate(
          'https://example.com/Bay3ahERP_Setup_v1.0.8.exe',
          expectedSha256: 'a' * 64,
          targetVersion: '1.0.8',
          maxRetries: 3,
          supportDirectory: dir,
          fileDownloader: (_, savePath) async {
            attempts++;
            await File(savePath).writeAsBytes(utf8.encode('corrupted-$attempts'));
          },
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('SHA-256 غير مطابق بعد 3 محاولات'),
          ),
        ),
      );

      expect(attempts, 3);
      expect(dir.listSync().whereType<File>(), isEmpty);
    });

    test('missing SHA-256 rejects version >= 1.0.7 but allows older versions', () async {
      final dir = await Directory.systemTemp.createTemp('bay3ah_sha_ver_');
      addTearDown(() => dir.delete(recursive: true));

      await expectLater(
        () => AppUpdateService.downloadUpdate(
          'https://example.com/Bay3ahERP_Setup_v1.0.7.exe',
          expectedSha256: null,
          targetVersion: '1.0.7',
          supportDirectory: dir,
          fileDownloader: (_, savePath) async {
            await File(savePath).writeAsBytes(utf8.encode('v107'));
          },
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('يفتقد توقيع الأمان (SHA-256)'),
          ),
        ),
      );

      final legacyPath = await AppUpdateService.downloadUpdate(
        'https://example.com/Bay3ahERP_Setup_v1.0.6.exe',
        expectedSha256: null,
        targetVersion: '1.0.6',
        supportDirectory: dir,
        fileDownloader: (_, savePath) async {
          await File(savePath).writeAsBytes(utf8.encode('v106'));
        },
      );
      expect(File(legacyPath).existsSync(), isTrue);
    });

    test('hashFetchFailed surfaces temporary retry message without permanently blocking', () async {
      await expectLater(
        () => AppUpdateService.downloadUpdate(
          'https://example.com/Bay3ahERP_Setup_v1.0.8.exe',
          targetVersion: '1.0.8',
          hashFetchFailed: true,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('مشكلة مؤقتة في الشبكة'),
          ),
        ),
      );
    });
  });

  group('2. Returns Split-Payment Cap & CostSnapshot Reversal', () {
    test('enforces split payment caps and logs costSnapshot reversal', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final returnsDs = ReturnsLocalDataSourceImpl(db, bp, tx, invDs);
      final now = DateTime(2026, 6, 1);

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-1',
              branchId: 'default',
              name: 'عام',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'p-1',
              branchId: 'default',
              name: 'جاكيت',
              categoryId: 'cat-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'v-1',
              branchId: 'default',
              productId: 'p-1',
              sku: 'SKU-J1',
              color: 'أسود',
              size: 'L',
              quantity: const drift.Value(5),
              costPrice: 30000, // current cost changed later, sale was 15000
              sellPrice: 50000,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-split-1',
              branchId: 'default',
              shortRef: 'INV-SP-1',
              cashierId: 'admin',
              subtotal: 100000,
              discountType: 'none',
              total: 100000,
              paymentMethod: 'split',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si-sp-1',
              branchId: 'default',
              saleId: 'sale-split-1',
              variantId: 'v-1',
              productName: 'جاكيت',
              color: 'أسود',
              size: 'L',
              qty: 2,
              priceSnapshot: 50000,
              costSnapshot: 15000,
              lineTotal: 100000,
              createdAt: now,
            ),
          );
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;
      await db.into(db.salePayments).insert(
            SalePaymentsCompanion.insert(
              id: 'sp-cash',
              branchId: 'default',
              saleId: 'sale-split-1',
              method: 'cash',
              amountPiasters: 60000,
              createdAt: nowSec,
              updatedAt: nowSec,
            ),
          );
      await db.into(db.salePayments).insert(
            SalePaymentsCompanion.insert(
              id: 'sp-card',
              branchId: 'default',
              saleId: 'sale-split-1',
              method: 'card',
              amountPiasters: 40000,
              createdAt: nowSec,
              updatedAt: nowSec,
            ),
          );

      // Exceeding original card cap (40000) with explicit card refund (50000) must fail
      await expectLater(
        () => returnsDs.processReturn(
          saleId: 'sale-split-1',
          items: const [
            ReturnItemEntity(
              saleItemId: 'si-sp-1',
              variantId: 'v-1',
              productName: 'جاكيت',
              color: 'أسود',
              size: 'L',
              maxQty: 2,
              qty: 1,
              refundUnitPrice: 50000,
            ),
          ],
          reason: 'مقاس غير مناسب',
          userId: 'admin',
          refunds: const [
            PaymentRefund(
              salePaymentId: 'sp-card',
              method: 'card',
              amountPiasters: 50000,
            ),
          ],
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('يتجاوز المتاح من المدفوع أصلاً بهذه الطريقة'),
          ),
        ),
      );

      // Auto distribution for 70000 refund across 60000 cash + 40000 card
      await returnsDs.processReturn(
        saleId: 'sale-split-1',
        items: const [
          ReturnItemEntity(
            saleItemId: 'si-sp-1',
            variantId: 'v-1',
            productName: 'جاكيت',
            color: 'أسود',
            size: 'L',
            maxQty: 2,
            qty: 1,
            refundUnitPrice: 70000,
          ),
        ],
        reason: 'إرجاع جزئي',
        userId: 'admin',
      );

      final moves = await (db.select(db.cashMovements)
            ..where((m) => m.type.equals('refund')))
          .get();
      expect(moves.length, 2);
      final cashRefund = moves.firstWhere((m) => m.method == 'cash').amountPiasters;
      final cardRefund = moves.firstWhere((m) => m.method == 'card').amountPiasters;
      expect(cashRefund, 60000);
      expect(cardRefund, 10000);

      final syncRow = await (db.select(db.syncQueue)
            ..where((s) => s.entity.equals('return')))
          .getSingle();
      final payload = jsonDecode(syncRow.payload) as Map<String, dynamic>;
      // Must use sale_items.costSnapshot (15000), not current variant costPrice (30000)
      expect(payload['costReversedPiasters'], 15000);
    });
  });

  group('3. Idempotency (operationId) for POS Checkout & Installment Payments', () {
    test('PosLocalDataSource.checkout with same operationId creates only one sale', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final posDs = PosLocalDataSource(db, bp, tx, invDs);
      final now = DateTime(2026, 6, 1);

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-1',
              branchId: 'default',
              name: 'عام',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'p-1',
              branchId: 'default',
              name: 'بنطلون',
              categoryId: 'cat-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'v-1',
              branchId: 'default',
              productId: 'p-1',
              sku: 'SKU-P1',
              color: 'أزرق',
              size: '32',
              quantity: const drift.Value(10),
              costPrice: 10000,
              sellPrice: 20000,
              createdAt: now,
              updatedAt: now,
            ),
          );

      const opId = 'pos-op-12345';
      final items = [
        {
          'variantId': 'v-1',
          'name': 'بنطلون',
          'color': 'أزرق',
          'size': '32',
          'qty': 1,
          'price': 20000,
          'cost': 10000,
        },
      ];

      final id1 = await posDs.checkout(
        items: items,
        total: 20000,
        cashierId: 'admin',
        operationId: opId,
      );
      final id2 = await posDs.checkout(
        items: items,
        total: 20000,
        cashierId: 'admin',
        operationId: opId,
      );

      expect(id2, id1);
      final sales = await db.select(db.sales).get();
      expect(sales.length, 1);
      final variant = await (db.select(db.productVariants)
            ..where((v) => v.id.equals('v-1')))
          .getSingle();
      expect(variant.quantity, 9);
    });

    test('InstallmentsFacadeImpl.recordPayment with same operationId records only one payment', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final auth = _FakeAuthDs();
      final fg = FeatureGate(db, auth, tx, bp);
      await fg.setFeatureEnabled(FeatureKeys.installments, true, userId: 'admin-1');
      final pinSvc = ManagerPinService(db, tx, bp, auth, fg);
      await pinSvc.setPin(pin: '1234', userId: 'admin-1');
      final facade = InstallmentsFacadeImpl(db, tx, bp, auth, fg, pinSvc);
      final now = DateTime(2026, 6, 1);

      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              branchId: 'default',
              name: 'عميل قسط',
              phone: '01012345678',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-1',
              branchId: 'default',
              shortRef: 'INV-1',
              cashierId: 'admin-1',
              customerId: const drift.Value('cust-1'),
              subtotal: 40000,
              discountType: 'none',
              total: 40000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      final cRes = await facade.createContract(
        saleId: 'sale-1',
        customerId: 'cust-1',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 2,
        startDate: now,
        pin: '1234',
      );
      final contract = cRes.getOrElse(() => throw Exception());

      const payOpId = 'inst-pay-op-999';
      final p1 = await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 20000,
        paymentMethod: 'cash',
        pin: '1234',
        operationId: payOpId,
      );
      final p2 = await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 20000,
        paymentMethod: 'cash',
        pin: '1234',
        operationId: payOpId,
      );

      expect(p1.isRight(), isTrue);
      expect(p2.isRight(), isTrue);
      expect(
        p2.getOrElse(() => throw Exception()).id,
        p1.getOrElse(() => throw Exception()).id,
      );

      final payments = await db.select(db.installmentPayments).get();
      expect(payments.length, 1);
      final updatedContract =
          (await facade.getContract(contract.id)).getOrElse(() => throw Exception());
      expect(updatedContract.remainingPiasters, 20000);
    });
  });

  group('4. Pro-Rata Invoice Discount vs CostPrice Guard', () {
    test('detects below-cost unit price after pro-rata invoice discount distribution', () {
      const cart = [
        SaleItemEntity(
          variantId: 'v-1',
          productName: 'قميص',
          color: 'أبيض',
          size: 'L',
          price: 12000, // 120 EGP nominal (>= 100 cost)
          quantity: 2,
          discount: 0,
        ),
      ];

      // 25% invoice-level discount: subtotal 24000 -> total 18000 (90 EGP/unit < 100 cost)
      final result = PosDiscountGuard.evaluate(
        cart: cart,
        costLookup: (_) => 10000, // 100 EGP cost
        subtotalPiasters: 24000,
        totalPiasters: 18000,
        maxDiscountPercent: 30.0,
        preventBelowCostSale: true,
      );

      expect(result.exceedsMaxDiscount, isFalse);
      expect(result.hasBelowCostSale, isTrue);
      expect(result.belowCostItemName, 'قميص');
      expect(result.belowCostEffectiveUnitPrice, closeTo(9000, 0.1));
    });
  });

  group('5. Soft-Delete Protection Guards (Product, Supplier, Category)', () {
    test('blocks soft-delete for product with stock, supplier with balance/purchases, and category with products', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final prodDs = ProductLocalDataSource(db, bp, tx);
      final catDs = CategoryLocalDataSource(db, bp);
      final purchDs = PurchasesLocalDataSourceImpl(db, bp);
      final now = DateTime(2026, 6, 1);

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-guard',
              branchId: 'default',
              name: 'تيشيرتات',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-guard',
              branchId: 'default',
              name: 'تيشيرت',
              categoryId: 'cat-guard',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-guard',
              branchId: 'default',
              productId: 'prod-guard',
              sku: 'SKU-G1',
              color: 'أحمر',
              size: 'M',
              quantity: const drift.Value(5),
              costPrice: 10000,
              sellPrice: 20000,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.suppliers).insert(
            SuppliersCompanion.insert(
              id: 'sup-guard',
              branchId: 'default',
              name: 'مورد نشط',
              balance: const drift.Value(50000),
              createdAt: now,
              updatedAt: now,
            ),
          );

      await expectLater(
        () => catDs.deleteCategory('cat-guard'),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('منتج نشط'))),
      );
      await expectLater(
        () => prodDs.softDeleteProduct('prod-guard'),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('رصيد متاح في المخزون'))),
      );
      await expectLater(
        () => purchDs.deleteSupplier('sup-guard'),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('رصيد مستحق'))),
      );
    });
  });
}
