import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/services/mobile_wifi_scanner_service.dart';
import 'package:clothes_erp/core/utils/quantity_guard.dart';
import 'package:clothes_erp/features/inventory/data/datasources/inventory_local_data_source.dart';
import 'package:clothes_erp/features/returns/data/datasources/returns_local_data_source.dart';
import 'package:clothes_erp/features/returns/domain/entities/return_item_entity.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/domain/models/cashier_permissions_config.dart';
import 'package:clothes_erp/features/customers/data/datasources/customers_local_data_source.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_whatsapp_helper.dart';
import 'package:clothes_erp/features/shifts/domain/entities/shift_entity.dart';
import 'package:clothes_erp/features/shifts/domain/entities/shift_summary_entity.dart';
import 'package:clothes_erp/features/shifts/presentation/services/z_report_service.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:excel/excel.dart' as xl;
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
  Future<void> cacheUser(UserModel user) async {}
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async {}
}

void main() {
  group('1. Installment Deferral (shiftRemaining & moveToEnd)', () {
    late AppDatabase db;
    late InstallmentsFacadeImpl facade;
    const managerPin = '1234';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final authDs = _FakeAuthDs();
      final tx = TxWriter(db);
      final branch = BranchProvider(db);
      final gate = FeatureGate(db, authDs, tx, branch);
      final pinService = ManagerPinService(db, tx, branch, authDs, gate);
      await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: 'admin-1');
      await pinService.setPin(pin: managerPin, userId: 'admin-1');
      facade = InstallmentsFacadeImpl(db, tx, branch, authDs, gate, pinService);
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> seedSaleAndCustomer(String saleId, String custId) async {
      final now = DateTime.now();
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: custId,
              branchId: 'default',
              name: 'عميل اختبار',
              phone: '01000000000',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: saleId,
              shortRef: 'S-$saleId',
              branchId: 'default',
              cashierId: 'admin-1',
              date: now,
              subtotal: 100000,
              discountType: 'amount',
              total: 100000,
              paymentMethod: 'installment',
              createdAt: now,
              updatedAt: now,
            ),
          );
    }

    test('deferInstallment shiftRemaining returns overdue contract to active and updates schedule', () async {
      await seedSaleAndCustomer('s-def-1', 'c-def-1');
      final now = DateTime.now();
      // 1-installment contract whose due date was 5 days ago -> overdue
      final start = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 20));
      final cRes = await facade.createContract(
        saleId: 's-def-1',
        customerId: 'c-def-1',
        totalPiasters: 50000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 1,
        intervalDays: 15, // due 5 days ago
        startDate: start,
        pin: managerPin,
      );
      final contract = cRes.getOrElse(() => throw Exception());
      // Force DB status = overdue to verify recovery to active
      await (db.update(db.customerInstallments)..where((t) => t.id.equals(contract.id)))
          .write(const CustomerInstallmentsCompanion(status: drift.Value('overdue')));

      final deferRes = await facade.deferInstallment(
        contractId: contract.id,
        installmentNumber: 1,
        mode: InstallmentDeferralMode.shiftRemaining,
        reason: 'ظرف عائلي طارئ',
        pin: managerPin,
      );
      expect(deferRes.isRight(), isTrue);

      final updated = (await facade.getContract(contract.id)).getOrElse(() => throw Exception());
      expect(updated.status, 'active');
      expect(updated.deferrals.length, 1);
      expect(updated.endDate.isAfter(now), isTrue);
      expect(updated.contractNotes, contains('ظرف عائلي طارئ'));

      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: updated,
        payments: const [],
      );
      expect(built.schedule.first.isDeferred, isTrue);
      expect(built.schedule.first.deferralReason, 'ظرف عائلي طارئ');
    });

    test('deferInstallment moveToEnd moves only target installment after last installment', () async {
      await seedSaleAndCustomer('s-def-2', 'c-def-2');
      final now = DateTime.now();
      final cRes = await facade.createContract(
        saleId: 's-def-2',
        customerId: 'c-def-2',
        totalPiasters: 90000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 3,
        intervalDays: 30,
        startDate: now,
        pin: managerPin,
      );
      final contract = cRes.getOrElse(() => throw Exception());
      final originalEnd = contract.endDate;

      final deferRes = await facade.deferInstallment(
        contractId: contract.id,
        installmentNumber: 1,
        mode: InstallmentDeferralMode.moveToEnd,
        reason: 'تأجيل القسط الأول لنهاية العقد',
        pin: managerPin,
      );
      expect(deferRes.isRight(), isTrue);

      final updated = (await facade.getContract(contract.id)).getOrElse(() => throw Exception());
      expect(updated.endDate, originalEnd.add(const Duration(days: 30)));
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: updated,
        payments: const [],
      );
      expect(built.schedule.length, 3);
      expect(built.schedule.last.isDeferred, isTrue);
      expect(built.schedule.last.dueDate, originalEnd.add(const Duration(days: 30)));
    });

    test('deferInstallment carryRemainderToEnd locks paid part and adds remainder as new installment at end', () async {
      await seedSaleAndCustomer('s-def-3', 'c-def-3');
      final now = DateTime.now();
      final cRes = await facade.createContract(
        saleId: 's-def-3',
        customerId: 'c-def-3',
        totalPiasters: 90000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 3,
        intervalDays: 30,
        startDate: now,
        pin: managerPin,
      );
      final contract = cRes.getOrElse(() => throw Exception());
      // Pay 10,000 out of 30,000 on installment #1 (partial payment)
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        pin: managerPin,
        paidAt: now,
      );

      final deferRes = await facade.deferInstallment(
        contractId: contract.id,
        installmentNumber: 1,
        mode: InstallmentDeferralMode.carryRemainderToEnd,
        reason: 'سداد جزء وتأجيل الباقي',
        pin: managerPin,
      );
      expect(deferRes.isRight(), isTrue);

      final updated = (await facade.getContract(contract.id)).getOrElse(() => throw Exception());
      final payments = (await facade.listPayments(contract.id)).getOrElse(() => []);
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: updated,
        payments: payments,
      );
      expect(built.schedule.length, 4);
      expect(built.allocations[0].isPaid, isTrue);
      expect(built.allocations[0].entry.amountPiasters, 10000);
      expect(built.allocations[1].entry.amountPiasters, 30000);
      expect(built.allocations[2].entry.amountPiasters, 30000);
      expect(built.allocations[3].entry.amountPiasters, 20000);
      expect(built.allocations[3].entry.isDeferred, isTrue);
    });
  });

  group('6. Optional Customer Phone & Excel Import Without Phone', () {
    test('CustomersLocalDataSource allows multiple customers without phone without UNIQUE collision', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ds = CustomersLocalDataSourceImpl(
        db,
        BranchProvider(db),
        TxWriter(db),
      );

      await ds.addCustomer(name: 'عميل أول بدون رقم', phone: '');
      await ds.addCustomer(name: 'عميل ثاني بدون رقم', phone: '');

      final list = await ds.getCustomers();
      expect(list.length, 2);
      for (final c in list) {
        expect(c.phone, startsWith(CustomerEntity.noPhonePrefix));
        expect(CustomerEntity.isRealPhoneValue(c.phone), isFalse);
        expect(CustomerEntity.displayPhoneFor(c.phone), 'بدون رقم');
      }
    });

    test('ExcelWorkbookService imports customers by name only when phone is empty', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final svc = ExcelWorkbookService(db, BranchProvider(db), TxWriter(db));

      final workbook = xl.Excel.createExcel();
      final sheet = workbook['العملاء'];
      workbook.delete('Sheet1');
      sheet.appendRow([xl.TextCellValue('اسم العميل'), xl.TextCellValue('رقم الهاتف')]);
      sheet.appendRow([xl.TextCellValue('عميل إكسل 1'), xl.TextCellValue('')]);
      sheet.appendRow([xl.TextCellValue('عميل إكسل 2'), xl.TextCellValue('')]);
      final bytes = workbook.encode()!;

      final preview = await svc.analyzeSheetWithMapping(
        Uint8List.fromList(bytes),
        const ExcelColumnMapping(
          sheetName: 'العملاء',
          entity: ExcelImportEntity.customers,
          fieldToColumnIndex: {'name': 0, 'phone': 1},
        ),
      );

      expect(preview.newCustomers.length, 2);
      expect(preview.issues.where((i) => i.severity == ExcelIssueSeverity.error), isEmpty);

      final result = await svc.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(result.customersAdded, 2);

      final saved = await db.select(db.customers).get();
      expect(saved.length, 2);
      expect(saved.every((c) => c.phone.startsWith('__NO_PHONE__')), isTrue);
    });
  });

  group('2. Multiple WhatsApp Phones & Guarantor Message', () {
    test('collectRecipients gathers unique customer and guarantor numbers and formats guarantor message', () {
      final recipients = InstallmentWhatsAppHelper.collectRecipients(
        primaryPhone: '01012345678',
        secondaryPhone: '01012345678', // duplicate of primary -> deduped
        guarantorName: 'خالد محمود',
        guarantorPhone: '01198765432',
      );

      expect(recipients.length, 2);
      expect(recipients[0].isGuarantor, isFalse);
      expect(recipients[1].isGuarantor, isTrue);
      expect(recipients[1].label, contains('خالد محمود'));

      final uri = InstallmentWhatsAppHelper.buildWhatsAppUri(
        phone: recipients[1].phone,
        storeName: 'متجر النور',
        customerName: 'أحمد سمير',
        dueAmountPiasters: 45000,
        dueDate: DateTime(2026, 12, 10),
        isGuarantor: true,
        guarantorName: recipients[1].guarantorName,
      );
      expect(uri, isNotNull);
      expect(uri!.path, '/201198765432');
      final text = uri.queryParameters['text'] ?? '';
      expect(text, contains('خالد محمود'));
      expect(text, contains('أحمد سمير'));
      expect(text, contains('450.00 ج.م'));
      expect(text, contains('الضامن'));
    });
  });

  group('3. CashierPermissionsConfig Max Discount & Below-Cost Guard', () {
    test('serializes and deserializes maxDiscountPercent and preventBelowCostSale', () {
      const cfg = CashierPermissionsConfig(
        allowManualDiscount: true,
        maxDiscountPercent: 15.0,
        preventBelowCostSale: true,
      );
      final roundTrip = CashierPermissionsConfig.fromJson(cfg.toJson());
      expect(roundTrip.allowManualDiscount, isTrue);
      expect(roundTrip.maxDiscountPercent, 15.0);
      expect(roundTrip.preventBelowCostSale, isTrue);

      final defaults = CashierPermissionsConfig.fromMap(const {});
      expect(defaults.maxDiscountPercent, 100.0);
      expect(defaults.preventBelowCostSale, isFalse);
    });
  });

  group('4. Z-Report Owner WhatsApp Summary Text', () {
    test('generateWhatsAppText includes cashier, sales, returns, expenses, and variance', () {
      final now = DateTime.now();
      final summary = ShiftSummaryEntity(
        shift: ShiftEntity(
          id: 'shift-abc12345',
          branchId: 'default',
          cashierId: 'c1',
          cashierName: 'محمد كاشير',
          openedAt: now.subtract(const Duration(hours: 8)),
          closedAt: now,
          openingBalance: 10000,
          countedBalance: 55000,
          difference: 0,
          createdAt: now,
          updatedAt: now,
        ),
        cashSales: 50000,
        cardSales: 25000,
        otherSales: 0,
        cashReturns: 2000,
        cashExpenses: 3000,
        expectedCashInDrawer: 55000,
        totalSalesCount: 12,
      );

      final text = ZReportService.generateWhatsAppText(summary);
      expect(text, contains('محمد كاشير'));
      expect(text, contains('500.00 ج.م'));
      expect(text, contains('250.00 ج.م'));
      expect(text, contains('30.00 ج.م'));
      expect(text, contains('20.00 ج.م'));
      expect(text, contains('مطابق تماماً'));
    });
  });

  group('5. MobileWifiScannerService LAN HTTP Server', () {
    test('starts local server, serves HTML, and emits scanned barcode via POST /scan', () async {
      final scanner = MobileWifiScannerService();
      addTearDown(scanner.dispose);

      final url = await scanner.start();
      expect(scanner.isRunning, isTrue);
      final parsed = Uri.parse(url);
      final token = parsed.queryParameters['token'];
      expect(token, isNotNull);

      final scannedFuture = scanner.onBarcodeScanned.first;

      final client = HttpClient();
      addTearDown(client.close);
      final getReq = await client.getUrl(parsed);
      final getRes = await getReq.close();
      expect(getRes.statusCode, 200);
      final htmlBody = await utf8.decoder.bind(getRes).join();
      expect(htmlBody, contains('capture="environment"'));
      expect(htmlBody, contains('accept="image/*"'));

      final postUri = parsed.replace(path: '/scan', queryParameters: {});
      final postReq = await client.postUrl(postUri);
      postReq.headers.contentType = ContentType.json;
      postReq.write(jsonEncode({'token': token, 'code': '6221234567890'}));
      final postRes = await postReq.close();
      expect(postRes.statusCode, 200);

      final emitted = await scannedFuture.timeout(const Duration(seconds: 3));
      expect(emitted, '6221234567890');
    });

    test('selectPreferredLanIp excludes virtual adapters and prefers real Wi-Fi/Ethernet 192.168.x.x', () {
      final chosen = MobileWifiScannerService.selectPreferredLanIp([
        (name: 'VirtualBox Host-Only Network', address: '192.168.56.1'),
        (name: 'vEthernet (WSL)', address: '172.24.16.1'),
        (name: 'DockerNAT', address: '172.17.0.1'),
        (name: 'VMware Network Adapter VMnet8', address: '192.168.111.1'),
        (name: 'Wi-Fi', address: '192.168.1.42'),
      ]);
      expect(chosen, '192.168.1.42');
    });
  });

  group('7. Preventive Guards & Maintenance', () {
    test('blocks return for sale with active installment and allows after cancellation', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final invDs = InventoryLocalDataSource(db, bp, tx);
      final returnsDs = ReturnsLocalDataSourceImpl(db, bp, tx, invDs);
      final now = DateTime(2026, 6, 1);

      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-r1',
              branchId: 'default',
              name: 'عام',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-r1',
              branchId: 'default',
              name: 'منتج تقسيط',
              categoryId: 'cat-r1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-r1',
              branchId: 'default',
              productId: 'prod-r1',
              sku: 'SKU-R1',
              color: 'أسود',
              size: 'L',
              quantity: const drift.Value(5),
              costPrice: 10000,
              sellPrice: 20000,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-r1',
              branchId: 'default',
              name: 'عميل قسط',
              phone: '01011112222',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-r1',
              branchId: 'default',
              shortRef: 'INV-R1',
              cashierId: 'admin',
              customerId: const drift.Value('cust-r1'),
              subtotal: 20000,
              discountType: 'none',
              total: 20000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si-r1',
              branchId: 'default',
              saleId: 'sale-r1',
              variantId: 'var-r1',
              productName: 'منتج تقسيط',
              color: 'أسود',
              size: 'L',
              qty: 1,
              priceSnapshot: 20000,
              costSnapshot: 10000,
              lineTotal: 20000,
              createdAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-r1',
              branchId: 'default',
              saleId: 'sale-r1',
              customerId: 'cust-r1',
              totalPiasters: 20000,
              principalPiasters: 20000,
              interestBp: 0,
              monthlyAmountPiasters: 10000,
              remainingPiasters: 20000,
              durationMonths: 2,
              startDate: now,
              endDate: DateTime(2026, 8, 1),
              status: const drift.Value('active'),
              createdBy: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );

      const returnItems = [
        ReturnItemEntity(
          saleItemId: 'si-r1',
          variantId: 'var-r1',
          productName: 'منتج تقسيط',
          color: 'أسود',
          size: 'L',
          maxQty: 1,
          qty: 1,
          refundUnitPrice: 20000,
        ),
      ];

      await expectLater(
        () => returnsDs.processReturn(
          saleId: 'sale-r1',
          items: returnItems,
          reason: 'رغبة العميل',
          userId: 'admin',
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('هذه الفاتورة مرتبطة بعقد تقسيط نشط'),
          ),
        ),
      );

      // Cancel the installment contract, then return should succeed
      await (db.update(db.customerInstallments)
            ..where((c) => c.id.equals('inst-r1')))
          .write(const CustomerInstallmentsCompanion(status: drift.Value('cancelled')));

      await returnsDs.processReturn(
        saleId: 'sale-r1',
        items: returnItems,
        reason: 'بعد إلغاء القسط',
        userId: 'admin',
      );
      final returned = await db.select(db.returns).get();
      expect(returned.length, 1);
    });

    test('blocks softDeleteCustomer when customer has active installment contract', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bp = BranchProvider(db);
      final tx = TxWriter(db);
      final custDs = CustomersLocalDataSourceImpl(db, bp, tx);
      final now = DateTime(2026, 6, 1);

      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-del-1',
              branchId: 'default',
              name: 'عميل نشط',
              phone: '01099998888',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-del-1',
              branchId: 'default',
              shortRef: 'INV-DEL-1',
              cashierId: 'admin',
              customerId: const drift.Value('cust-del-1'),
              subtotal: 10000,
              discountType: 'none',
              total: 10000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-del-1',
              branchId: 'default',
              saleId: 'sale-del-1',
              customerId: 'cust-del-1',
              totalPiasters: 10000,
              principalPiasters: 10000,
              interestBp: 0,
              monthlyAmountPiasters: 5000,
              remainingPiasters: 10000,
              durationMonths: 2,
              startDate: now,
              endDate: DateTime(2026, 8, 1),
              status: const drift.Value('active'),
              createdBy: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );

      await expectLater(
        () => custDs.softDeleteCustomer('cust-del-1'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('لا يمكن حذف عميل لديه عقود تقسيط نشطة أو مديونية غير مسددة.'),
          ),
        ),
      );
    });

    test('QuantityGuard rejects barcode-like quantities >= 100000', () {
      expect(QuantityGuard.isLikelyBarcodeQuantity(1), isFalse);
      expect(QuantityGuard.isLikelyBarcodeQuantity(99999), isFalse);
      expect(QuantityGuard.isLikelyBarcodeQuantity(100000), isTrue);
      expect(QuantityGuard.isLikelyBarcodeQuantity(6221234567890), isTrue);
    });

    test('AppUpdateService.cleanupOldUpdateFiles deletes old update_*.exe and update_*.zip files only', () async {
      final tempDir = await Directory.systemTemp.createTemp('bay3ah_upd_clean_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final oldExe = File('${tempDir.path}${Platform.pathSeparator}update_111_setup.exe');
      final oldZip = File('${tempDir.path}${Platform.pathSeparator}update_222_patch.zip');
      final keepDb = File('${tempDir.path}${Platform.pathSeparator}bay3ah.sqlite');
      await oldExe.writeAsString('exe');
      await oldZip.writeAsString('zip');
      await keepDb.writeAsString('db');

      final deleted = await AppUpdateService.cleanupOldUpdateFiles(directory: tempDir);
      expect(deleted, 2);
      expect(oldExe.existsSync(), isFalse);
      expect(oldZip.existsSync(), isFalse);
      expect(keepDb.existsSync(), isTrue);
    });
  });
}
