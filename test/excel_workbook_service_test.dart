import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/services/safe_excel_reader.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/partners/domain/entities/partner_entity.dart';
import 'package:clothes_erp/features/settings/presentation/screens/excel_migration_screen.dart';
import 'package:clothes_erp/features/settings/presentation/widgets/excel_migration_card.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late BranchProvider branchProvider;
  late TxWriter txWriter;
  late ExcelWorkbookService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    branchProvider = BranchProvider(db);
    txWriter = TxWriter(db);
    service = ExcelWorkbookService(db, branchProvider, txWriter);
  });

  tearDown(() async {
    await db.close();
  });

  group('Full Linked Workbook Export', () {
    test('exports 19 linked sheets with valid live Excel formulas', () async {
      final now = DateTime(2026, 6, 15, 14, 30);
      const branchId = 'branch-1';

      // Seed category, product, variant (with wholesalePrice)
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-1',
              branchId: branchId,
              name: 'تيشيرتات',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.products).insert(
            ProductsCompanion.insert(
              id: 'prod-1',
              branchId: branchId,
              name: 'تيشيرت بولو',
              categoryId: 'cat-1',
              minStock: const drift.Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-1',
              branchId: branchId,
              productId: 'prod-1',
              sku: 'SKU-POLO-1',
              color: 'أسود',
              size: 'L',
              quantity: const drift.Value(10),
              costPrice: 20000,
              sellPrice: 35000,
              wholesalePrice: const drift.Value(29000),
              createdAt: now,
              updatedAt: now,
            ),
          );

      // Seed customer, supplier, partner
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              branchId: branchId,
              name: 'أحمد علي',
              phone: '01011112222',
              customerType: const drift.Value('wholesale'),
              discountPercent: const drift.Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.suppliers).insert(
            SuppliersCompanion.insert(
              id: 'sup-1',
              branchId: branchId,
              name: 'مصنع الدلتا',
              phone: const drift.Value('01233334444'),
              balance: const drift.Value(500000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final partner = PartnerEntity(
        id: 'p-1',
        name: 'شريك أول',
        phone: '01500000000',
        percentage: 50.0,
        capital: 10000000,
        createdAt: now,
      );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'partners_registry',
              value: jsonEncode([partner.toJson()]),
              updatedAt: now,
            ),
          );

      // Seed sale + item + installment + payment + expense + purchase + return
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale-1',
              branchId: branchId,
              shortRef: 'INV-1001',
              cashierId: 'admin',
              customerId: const drift.Value('cust-1'),
              subtotal: 70000,
              discountType: 'none',
              total: 70000,
              paymentMethod: 'cash',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.saleItems).insert(
            SaleItemsCompanion.insert(
              id: 'si-1',
              branchId: branchId,
              saleId: 'sale-1',
              variantId: 'var-1',
              productName: 'تيشيرت بولو',
              color: 'أسود',
              size: 'L',
              qty: 2,
              priceSnapshot: 35000,
              costSnapshot: 20000,
              lineTotal: 70000,
              createdAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-1',
              branchId: branchId,
              saleId: 'sale-1',
              customerId: 'cust-1',
              totalPiasters: 120000,
              downPaymentPiasters: const drift.Value(20000),
              principalPiasters: 100000,
              interestBp: 1000,
              monthlyAmountPiasters: 22000,
              remainingPiasters: 88000,
              durationMonths: 5,
              startDate: now,
              endDate: DateTime(2026, 11, 15),
              createdBy: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'pay-1',
              branchId: branchId,
              customerInstallmentId: 'inst-1',
              amountPiasters: 22000,
              paymentMethod: 'cash',
              paidAt: now,
              recordedBy: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.expenses).insert(
            ExpensesCompanion.insert(
              id: 'exp-1',
              branchId: branchId,
              category: 'إيجار',
              amount: 15000,
              userId: 'admin',
              expenseDate: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.purchases).insert(
            PurchasesCompanion.insert(
              id: 'pur-1',
              branchId: branchId,
              supplierId: 'sup-1',
              purchaseDate: now,
              totalAmount: 100000,
              paidAmount: const drift.Value(40000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.returns).insert(
            ReturnsCompanion.insert(
              id: 'ret-1',
              branchId: branchId,
              saleId: const drift.Value('sale-1'),
              cashierId: 'admin',
              reason: 'مقاس غير مناسب',
              refundAmount: 35000,
              paymentMethod: 'cash',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );

      final result = await service.buildFullWorkbookBytes();
      expect(result.meta.sheetCount, 19);
      expect(result.meta.productsCount, 1);
      expect(result.meta.customersCount, 1);
      expect(result.meta.suppliersCount, 1);
      expect(result.meta.salesCount, 1);
      expect(result.meta.installmentsCount, 1);
      expect(result.meta.expensesCount, 1);

      final decoded = Excel.decodeBytes(result.bytes);
      expect(decoded.tables.containsKey('Sheet1'), isFalse);
      expect(decoded.tables.keys, containsAll([
        ExcelWorkbookService.sheetDashboard,
        ExcelWorkbookService.sheetProducts,
        ExcelWorkbookService.sheetCustomers,
        ExcelWorkbookService.sheetSuppliers,
        ExcelWorkbookService.sheetPartners,
        ExcelWorkbookService.sheetSales,
        ExcelWorkbookService.sheetSaleItems,
        ExcelWorkbookService.sheetInstallments,
        ExcelWorkbookService.sheetInstallmentPayments,
        ExcelWorkbookService.sheetExpenses,
        ExcelWorkbookService.sheetPurchases,
        ExcelWorkbookService.sheetReturns,
      ]));

      // Verify live formulas exist across linked sheets
      final dash = decoded.tables[ExcelWorkbookService.sheetDashboard]!;
      expect(dash.rows[1][1]?.value, isA<FormulaCellValue>());
      expect(
        (dash.rows[1][1]!.value as FormulaCellValue).formula,
        contains(ExcelWorkbookService.sheetSales),
      );
      expect(
        (dash.rows[5][1]!.value as FormulaCellValue).formula,
        'B4-B5',
      );

      final prod = decoded.tables[ExcelWorkbookService.sheetProducts]!;
      expect(
        prod.rows[1][7]?.value,
        anyOf(IntCellValue(290), DoubleCellValue(290.0)),
      ); // wholesale price
      expect(
        (prod.rows[1][10]!.value as FormulaCellValue).formula,
        'F2*I2',
      );

      final cust = decoded.tables[ExcelWorkbookService.sheetCustomers]!;
      expect(
        (cust.rows[1][6]!.value as FormulaCellValue).formula,
        contains("SUMIF('${ExcelWorkbookService.sheetSales}'"),
      );

      final partnerSheet = decoded.tables[ExcelWorkbookService.sheetPartners]!;
      expect(
        (partnerSheet.rows[1][5]!.value as FormulaCellValue).formula,
        "'${ExcelWorkbookService.sheetDashboard}'!B6*(C2/100)",
      );
    });

    test('exports cleanly on empty DB without invalid inverted ranges', () async {
      final result = await service.buildFullWorkbookBytes();
      final decoded = Excel.decodeBytes(result.bytes);
      final dash = decoded.tables[ExcelWorkbookService.sheetDashboard]!;
      // Empty sales should be numeric 0, not SUMIF(J2:J1)
      expect(
        dash.rows[1][1]?.value,
        anyOf(IntCellValue(0), DoubleCellValue(0.0)),
      );
      expect(dash.rows[12][1]?.value, IntCellValue(0));
    });
  });

  group('Migration Template & Multi-Sheet Import', () {
    test('template round-trip imports products, wholesale, customers, suppliers, and installments atomically', () async {
      final templateBytes = service.buildMigrationTemplateBytes();
      final inspection = service.inspectWorkbook(templateBytes);

      expect(inspection.hasMultiSheetTemplateMatch, isTrue);
      expect(
        inspection.sheets.map((s) => s.detectedEntity).toSet(),
        containsAll([
          ExcelImportEntity.products,
          ExcelImportEntity.customers,
          ExcelImportEntity.suppliers,
          ExcelImportEntity.installments,
        ]),
      );

      final preview = await service.analyzeMultiSheetWorkbook(templateBytes);
      expect(preview.errorCount, 0);
      expect(preview.newProducts.length, 2);
      expect(preview.newProducts.first.wholesalePricePiasters, 30000);
      expect(preview.newCustomers.length, 2);
      expect(preview.newSuppliers.length, 1);
      expect(preview.newInstallments.length, 1);

      final committed = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(committed.productsAdded, 2);
      expect(committed.customersAdded, 2);
      expect(committed.suppliersAdded, 1);
      expect(committed.installmentsAdded, 1);

      // Verify DB rows
      final variants = await db.select(db.productVariants).get();
      expect(variants.length, 2);
      expect(
        variants.firstWhere((v) => v.sku == 'POLO-BLK-L').wholesalePrice,
        30000,
      );

      final customers = await db.select(db.customers).get();
      expect(customers.length, 2);
      expect(
        customers.firstWhere((c) => c.phone == '01198765432').customerType,
        'wholesale',
      );

      final contracts = await db.select(db.customerInstallments).get();
      expect(contracts.length, 1);
      expect(contracts.first.principalPiasters, 200000); // 2400 - 400
      expect(contracts.first.remainingPiasters, 110000);
      expect(contracts.first.saleId, startsWith('MIGRATED_EXCEL_'));

      // Verify NO phantom cash movements injected into live drawer
      final cashMovements = await db.select(db.cashMovements).get();
      expect(cashMovements, isEmpty);

      // Verify inventory logs and audit log recorded
      final invLogs = await db.select(db.inventoryLogs).get();
      expect(invLogs.length, 2);
      final audits = await db.select(db.auditLogs).get();
      expect(audits.any((a) => a.entity == 'excel_migration'), isTrue);
    });

    test('conflict resolution supports addQuantity, update, and skip', () async {
      final templateBytes = service.buildMigrationTemplateBytes();
      final firstPreview = await service.analyzeMultiSheetWorkbook(templateBytes);
      await service.executeWorkbookImport(
        preview: firstPreview,
        userId: 'admin-1',
      );

      // Re-analyze same template -> all products/customers/suppliers are conflicts
      final secondPreview = await service.analyzeMultiSheetWorkbook(templateBytes);
      expect(secondPreview.newProducts, isEmpty);
      expect(secondPreview.productConflicts.length, 2);
      expect(secondPreview.customerConflicts.length, 2);
      expect(secondPreview.supplierConflicts.length, 1);

      secondPreview.productConflicts[0].action = ExcelConflictAction.addQuantity;
      secondPreview.productConflicts[1].action = ExcelConflictAction.skip;
      for (final c in secondPreview.customerConflicts) {
        c.action = ExcelConflictAction.skip;
      }
      for (final s in secondPreview.supplierConflicts) {
        s.action = ExcelConflictAction.skip;
      }

      final res = await service.executeWorkbookImport(
        preview: WorkbookImportPreview(
          productConflicts: secondPreview.productConflicts,
          customerConflicts: secondPreview.customerConflicts,
          supplierConflicts: secondPreview.supplierConflicts,
        ),
        userId: 'admin-1',
      );
      expect(res.productsUpdated, 1);
      expect(res.productsSkipped, 1);
      expect(res.customersSkipped, 2);
      expect(res.suppliersSkipped, 1);

      final polo = await (db.select(db.productVariants)
            ..where((v) => v.sku.equals('POLO-BLK-L')))
          .getSingle();
      expect(polo.quantity, 50); // 25 + 25
    });
  });

  group('Smart Column Mapper & Validation', () {
    test('maps arbitrary shop Excel sheet with Arabic numerals and auto-generates SKU', () async {
      final excel = Excel.createExcel();
      final sheet = excel['شيت_المحل'];
      excel.setDefaultSheet('شيت_المحل');
      excel.delete('Sheet1');

      sheet.appendRow([
        TextCellValue('الموديل'),
        TextCellValue('القطاعي'),
        TextCellValue('الجملة'),
        TextCellValue('الجرد'),
      ]);
      sheet.appendRow([
        TextCellValue('جاكيت شتوي'),
        TextCellValue('٩٥٠'),
        TextCellValue('٨٠٠'),
        TextCellValue('١٢'),
      ]);
      // Invalid negative price row should be flagged as an issue, not crash
      sheet.appendRow([
        TextCellValue('صنف خطأ'),
        TextCellValue('-50'),
        TextCellValue('0'),
        TextCellValue('5'),
      ]);

      final bytes = Uint8List.fromList(excel.encode()!);
      final inspection = service.inspectWorkbook(bytes);
      expect(inspection.sheets.length, 1);

      final sheetInfo = inspection.sheets.first;
      final mapping = service.suggestMapping(
        sheetInfo,
        ExcelImportEntity.products,
      );
      expect(mapping.fieldToColumnIndex['productName'], 0);
      expect(mapping.fieldToColumnIndex['sellPrice'], 1);
      expect(mapping.fieldToColumnIndex['wholesalePrice'], 2);
      expect(mapping.fieldToColumnIndex['quantity'], 3);

      final preview = await service.analyzeSheetWithMapping(bytes, mapping);
      expect(preview.newProducts.length, 1);
      expect(preview.errorCount, 1);
      expect(preview.newProducts.first.sellPricePiasters, 95000);
      expect(preview.newProducts.first.wholesalePricePiasters, 80000);
      expect(preview.newProducts.first.quantity, 12);
      expect(preview.newProducts.first.sku, startsWith('MIG-'));

      final res = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(res.productsAdded, 1);
    });

    test('full export bytes can be re-imported into a fresh empty DB', () async {
      // Seed original DB from template
      final tpl = service.buildMigrationTemplateBytes();
      final p1 = await service.analyzeMultiSheetWorkbook(tpl);
      await service.executeWorkbookImport(preview: p1, userId: 'admin-1');
      final importedContract = await db.select(db.customerInstallments).getSingle();
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'migrated-pay-1',
              branchId: importedContract.branchId,
              customerInstallmentId: importedContract.id,
              amountPiasters: 165000,
              paymentMethod: 'cash',
              paidAt: DateTime(2026, 6, 20),
              receiptNumber: const drift.Value('RCPT-1'),
              recordedBy: 'admin-1',
              createdAt: DateTime(2026, 6, 20),
              updatedAt: DateTime(2026, 6, 20),
            ),
          );
      await (db.update(db.customerInstallments)
            ..where((t) => t.id.equals(importedContract.id)))
          .write(
        const CustomerInstallmentsCompanion(
          remainingPiasters: drift.Value(0),
          status: drift.Value('completed'),
        ),
      );

      // Export full 19-sheet linked workbook
      final exported = await service.buildFullWorkbookBytes();

      // Open a brand new empty DB and import from the full export workbook!
      final db2 = AppDatabase(NativeDatabase.memory());
      addTearDown(db2.close);
      final service2 = ExcelWorkbookService(
        db2,
        BranchProvider(db2),
        TxWriter(db2),
      );
      final preview2 = await service2.analyzeMultiSheetWorkbook(exported.bytes);
      expect(preview2.errorCount, 0);
      expect(preview2.newProducts.length, 2);
      expect(preview2.newCustomers.length, 2);
      expect(preview2.newSuppliers.length, 1);
      expect(preview2.newInstallments.length, 1);
      expect(preview2.newInstallmentPayments.length, 2);

      final res2 = await service2.executeWorkbookImport(
        preview: preview2,
        userId: 'admin-2',
      );
      expect(res2.productsAdded, 2);
      expect(res2.customersAdded, 2);
      expect(res2.suppliersAdded, 1);
      expect(res2.installmentsAdded, 1);
      expect(res2.installmentPaymentsAdded, 2);
    });
  });

  group('Excel Migration UI Widget Tests', () {
    testWidgets('ExcelMigrationCard renders all actions and opens wizard', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: ExcelMigrationCard(
                userId: 'admin-1',
                serviceOverride: service,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export_full_excel_btn')), findsOneWidget);
      expect(find.byKey(const Key('open_excel_wizard_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('download_excel_template_btn')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('open_excel_wizard_btn')));
      await tester.pumpAndSettle();

      expect(find.byType(ExcelMigrationScreen), findsOneWidget);
      expect(find.byKey(const Key('pick_excel_file_btn')), findsOneWidget);
      expect(find.byKey(const Key('download_template_btn')), findsOneWidget);
    });
  });

  group('SafeExcelReader Resilience Tests', () {
    test('sanitizes invalid numFmtId < 164 and falls back to direct XML when styles.xml breaks', () {
      // Build a minimal xlsx archive with invalid numFmtId="42" AND inlineStr + sharedStrings
      final archive = Archive();
      void addXml(String path, String xml) {
        final b = utf8.encode(xml);
        archive.addFile(ArchiveFile(path, b.length, b));
      }

      addXml(
        'xl/workbook.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="المنتجات" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
      );
      addXml(
        'xl/_rels/workbook.xml.rels',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '</Relationships>',
      );
      addXml(
        'xl/sharedStrings.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="1" uniqueCount="1">'
        '<si><t>تيشيرت قطن</t></si>'
        '</sst>',
      );
      addXml(
        'xl/styles.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<numFmts count="1"><numFmt numFmtId="42" formatCode="#,##0"/></numFmts>'
        '</styleSheet>',
      );
      addXml(
        'xl/worksheets/sheet1.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData>'
        '<row r="1"><c r="A1" t="inlineStr"><is><t>المنتج</t></is></c><c r="B1" t="inlineStr"><is><t>السعر</t></is></c></row>'
        '<row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2"><v>250</v></c></row>'
        '</sheetData>'
        '</worksheet>',
      );

      final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
      final wb = SafeExcelReader.read(bytes);
      expect(wb.sheets.containsKey('المنتجات'), isTrue);
      final rows = wb.sheets['المنتجات']!;
      expect(rows.length, 2);
      expect(rows[0], ['المنتج', 'السعر']);
      expect(rows[1], ['تيشيرت قطن', '250']);

      // Also verify ExcelWorkbookService.inspectWorkbook handles it seamlessly
      final inspection = service.inspectWorkbook(bytes);
      expect(inspection.sheets.length, 1);
      expect(inspection.sheets.first.name, 'المنتجات');
      expect(inspection.sheets.first.headers, ['المنتج', 'السعر']);
    });

    test('reads calculated <v> value for formulas and rejects encrypted/legacy files cleanly', () {
      final archive = Archive();
      void addXml(String path, String xml) {
        final b = utf8.encode(xml);
        archive.addFile(ArchiveFile(path, b.length, b));
      }

      addXml(
        'xl/workbook.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="أقساط" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
      );
      addXml(
        'xl/_rels/workbook.xml.rels',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '</Relationships>',
      );
      addXml(
        'xl/worksheets/sheet1.xml',
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData>'
        '<row r="1"><c r="A1" t="inlineStr"><is><t>الإجمالي</t></is></c><c r="B1" t="inlineStr"><is><t>المقدم</t></is></c><c r="C1" t="inlineStr"><is><t>المتبقي</t></is></c></row>'
        '<row r="2"><c r="A2"><v>2400</v></c><c r="B2"><v>400</v></c><c r="C2"><f>A2-B2</f><v>2000</v></c></row>'
        '</sheetData>'
        '</worksheet>',
      );

      final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
      final wb = SafeExcelReader.read(bytes);
      expect(wb.sheets['أقساط']![1], ['2400', '400', '2000']);

      // Encrypted / legacy OLE2 magic bytes
      final ole2Bytes = Uint8List.fromList([
        0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00,
      ]);
      expect(
        () => SafeExcelReader.read(ole2Bytes),
        throwsA(
          isA<ExcelUserException>().having(
            (e) => e.toString(),
            'message',
            contains('الملف محمي بكلمة سر أو بصيغة قديمة غير مدعومة'),
          ),
        ),
      );
    });
  });

  group('Enhanced Excel Migration & Export Tests', () {
    test('new migration template includes flexible installment columns and round-trips', () async {
      final templateBytes = service.buildMigrationTemplateBytes();
      final wb = SafeExcelReader.read(templateBytes);
      final instHeaders = wb.sheets[ExcelWorkbookService.sheetInstallments]!.first;
      expect(instHeaders, contains('عدد الأقساط'));
      expect(instHeaders, contains('دورية السداد (أيام)'));
      expect(instHeaders, contains('هاتف إضافي للعميل'));
      expect(instHeaders, contains('اسم الضامن'));
      expect(instHeaders, contains('هاتف الضامن'));

      final instructionsText = wb.sheets[ExcelWorkbookService.sheetInstructions]!
          .map((r) => r.join(' '))
          .join('\n');
      expect(instructionsText, contains('اختياري'));
      expect(instructionsText, contains('دورية السداد (أيام)'));

      final preview = await service.analyzeMultiSheetWorkbook(templateBytes);
      expect(preview.errorCount, 0);
      expect(preview.newInstallments.length, 1);
      expect(preview.newInstallments.first.guarantorName, 'محمد علي');
    });

    test('detects header row at row 2 or 3 and parses Arabic digits, currency, %, scientific phones, and serial dates', () async {
      final excel = Excel.createExcel();
      final sheet = excel['بيانات_مختلطة'];
      excel.delete('Sheet1');

      // Row 1: Big title banner
      sheet.appendRow([TextCellValue('تقرير العقود والعملاء - 2026')]);
      // Row 2: Blank row
      sheet.appendRow([TextCellValue('')]);
      // Row 3 (index 2): Real headers
      sheet.appendRow([
        TextCellValue('\u200Fاسم العميل\u200E'),
        TextCellValue('هاتف العميل'),
        TextCellValue('إجمالي العقد'),
        TextCellValue('المقدم'),
        TextCellValue('نسبة الفائدة'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('دورية السداد (أيام)'),
        TextCellValue('إجمالي المدفوع (ج.م)'),
        TextCellValue('تاريخ البداية'),
        TextCellValue('هاتف إضافي للعميل'),
        TextCellValue('اسم الضامن'),
        TextCellValue('هاتف الضامن'),
      ]);
      // Row 4: Arabic digits, currency, %, scientific phone, serial date (46188 = 2026-06-15)
      sheet.appendRow([
        TextCellValue('محمود\u00A0حسن'),
        TextCellValue('1.012345678E+9'),
        TextCellValue('٢٬٤٠٠ ج.م'),
        TextCellValue('٤٠٠ ج.م'),
        TextCellValue('١٠٪'),
        TextCellValue('٨'),
        TextCellValue('٧'),
        TextCellValue('١٬٠٠٠ ج.م'),
        TextCellValue('46188'),
        TextCellValue('1098765432'),
        TextCellValue('طارق فوزي'),
        TextCellValue('1234567890'),
      ]);
      // Row 5: Totals row (must be ignored)
      sheet.appendRow([TextCellValue('الإجمالي'), TextCellValue(''), TextCellValue('2400')]);

      final bytes = Uint8List.fromList(excel.encode()!);
      final inspection = service.inspectWorkbook(bytes);
      expect(inspection.sheets.length, 1);
      final info = inspection.sheets.first;
      expect(info.headerRowIndex, 2);
      expect(info.dataRowCount, 1);

      final mapping = service.suggestMapping(info, ExcelImportEntity.installments);
      final preview = await service.analyzeSheetWithMapping(bytes, mapping);
      expect(preview.errorCount, 0);
      expect(preview.newInstallments.length, 1);

      final row = preview.newInstallments.first;
      expect(row.customerName, 'محمود حسن');
      expect(row.customerPhone, '01012345678');
      expect(row.totalPiasters, 240000);
      expect(row.downPaymentPiasters, 40000);
      expect(row.interestBp, 1000);
      expect(row.durationMonths, 8);
      expect(row.intervalDays, 7);
      // remaining = total (2400) - paid (1000) = 1400 EGP = 140000 piasters
      expect(row.remainingPiasters, 140000);
      expect(row.startDate, DateTime(2026, 6, 15));
      expect(row.secondaryPhone, '01098765432');
      expect(row.guarantorName, 'طارق فوزي');
      expect(row.guarantorPhone, '01234567890');

      final res = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin',
      );
      expect(res.installmentsAdded, 1);

      final contracts = await db.select(db.customerInstallments).get();
      expect(contracts.length, 1);
      // 8 weekly installments from 2026-06-15 => +56 days => 2026-08-10
      expect(contracts.first.endDate, DateTime(2026, 8, 10));

      final metaRow = await (db.select(db.appMeta)
            ..where((t) => t.key.equals('installment_promissory_notes')))
          .getSingleOrNull();
      expect(metaRow, isNotNull);
      final decoded = jsonDecode(metaRow!.value) as Map<String, dynamic>;
      final contractMeta = decoded[contracts.first.id] as Map<String, dynamic>;
      expect(contractMeta['intervalDays'], 7);
      expect(contractMeta['secondaryPhone'], '01098765432');
      expect(contractMeta['guarantorName'], 'طارق فوزي');
      expect(contractMeta['guarantorPhone'], '01234567890');
    });

    test('exports installments without leaking __NO_PHONE__ and includes flexible meta columns', () async {
      final now = DateTime(2026, 6, 15);
      const branchId = 'branch-1';
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-no-phone',
              branchId: branchId,
              name: 'عميل بدون رقم',
              phone: '__NO_PHONE__cust-no-phone',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-flex-1',
              branchId: branchId,
              saleId: 'MIG-1',
              customerId: 'cust-no-phone',
              totalPiasters: 300000,
              downPaymentPiasters: const drift.Value(50000),
              principalPiasters: 250000,
              interestBp: 0,
              monthlyAmountPiasters: 62500,
              remainingPiasters: 187500,
              durationMonths: 4,
              startDate: now,
              endDate: DateTime(2026, 7, 13),
              createdBy: 'admin',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'installment_promissory_notes',
              value: jsonEncode({
                'inst-flex-1': {
                  'intervalDays': 7,
                  'secondaryPhone': '01055556666',
                  'guarantorName': 'كفيل تجريبي',
                  'guarantorPhone': '01144443333',
                },
              }),
              updatedAt: now,
            ),
          );

      final built = await service.buildFullWorkbookBytes();
      final wb = SafeExcelReader.read(built.bytes);
      final instRows = wb.sheets[ExcelWorkbookService.sheetInstallments]!;
      expect(instRows[0], contains('عدد الأقساط'));
      expect(instRows[0], contains('دورية السداد (أيام)'));
      expect(instRows[0], contains('قيمة القسط (ج.م)'));
      // Data row must export '' instead of '__NO_PHONE__...'
      expect(instRows[1][3], '');
      expect(instRows[1][15], '7');
      expect(instRows[1][16], '01055556666');
      expect(instRows[1][17], 'كفيل تجريبي');
      expect(instRows[1][18], '01144443333');
    });

    test('merges product variants under same product and warns on duplicate SKU across different products', () async {
      final excel = Excel.createExcel();
      final sheet = excel[ExcelWorkbookService.sheetProducts];
      excel.delete('Sheet1');
      sheet.appendRow([
        TextCellValue('اسم المنتج'),
        TextCellValue('الكود (SKU)'),
        TextCellValue('المقاس'),
        TextCellValue('اللون'),
        TextCellValue('سعر البيع (ج.م)'),
        TextCellValue('الكمية'),
      ]);
      sheet.appendRow([
        TextCellValue('قميص كتان'),
        TextCellValue('SHIRT-M'),
        TextCellValue('M'),
        TextCellValue('أبيض'),
        TextCellValue('450'),
        TextCellValue('10'),
      ]);
      sheet.appendRow([
        TextCellValue('قميص كتان'),
        TextCellValue('SHIRT-L'),
        TextCellValue('L'),
        TextCellValue('أسود'),
        TextCellValue('450'),
        TextCellValue('12'),
      ]);
      sheet.appendRow([
        TextCellValue('منتج آخر'),
        TextCellValue('SHIRT-M'),
        TextCellValue('XL'),
        TextCellValue('أزرق'),
        TextCellValue('500'),
        TextCellValue('5'),
      ]);

      final bytes = Uint8List.fromList(excel.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(preview.newProducts.length, 2);
      expect(preview.warningCount, 1);
      expect(preview.issues.first.message, contains('قميص كتان'));
      expect(preview.issues.first.message, contains('منتج آخر'));
    });

    test('auto-records OPENING_PAID installment payment when remaining < financedTotal without separate payments sheet', () async {
      final excel = Excel.createExcel();
      final instSheet = excel[ExcelWorkbookService.sheetInstallments];
      excel.delete('Sheet1');
      instSheet.appendRow([
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('إجمالي الفاتورة (ج.م)'),
        TextCellValue('المقدم (ج.م)'),
        TextCellValue('نسبة الفائدة (%)'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('المتبقي الحالي (ج.م)'),
        TextCellValue('تاريخ البداية'),
        TextCellValue('الحالة'),
      ]);
      instSheet.appendRow([
        TextCellValue('01099887766'),
        TextCellValue('سعيد حسن'),
        DoubleCellValue(2400),
        DoubleCellValue(400),
        DoubleCellValue(0),
        IntCellValue(4),
        DoubleCellValue(1000),
        TextCellValue('2025-01-01'),
        TextCellValue('نشط'),
      ]);

      final bytes = Uint8List.fromList(excel.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      final result = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(result.installmentsAdded, 1);
      expect(result.installmentPaymentsAdded, 2);

      final payments = await db.select(db.installmentPayments).get();
      expect(payments.length, 2);
      expect(payments.every((p) => p.receiptNumber == 'OPENING_PAID'), isTrue);
      expect(payments.fold<int>(0, (s, p) => s + p.amountPiasters), 100000);

      // Verify chronological allocation marks #1 & #2 paid, leaving #3 & #4 unpaid
      final contract = await db.select(db.customerInstallments).getSingle();
      final sched = InstallmentCalculator.calculateSchedule(
        principalPiasters: contract.totalPiasters,
        durationMonths: contract.durationMonths,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: 0,
        downPaymentPiasters: contract.downPaymentPiasters,
        startDate: contract.startDate,
      ).getOrElse(() => const []);
      final mappedPayments = payments
          .map(
            (p) => InstallmentPaymentEntity(
              id: p.id,
              branchId: p.branchId,
              customerInstallmentId: p.customerInstallmentId,
              amountPiasters: p.amountPiasters,
              paymentMethod: p.paymentMethod,
              paidAt: p.paidAt,
              receiptNumber: p.receiptNumber,
              recordedBy: p.recordedBy,
              createdAt: p.createdAt,
              updatedAt: p.updatedAt,
            ),
          )
          .toList();
      final allocs = InstallmentCalculator.allocatePaymentsToSchedule(
        schedule: sched,
        payments: mappedPayments,
      );
      expect(allocs[0].isPaid, isTrue);
      expect(allocs[1].isPaid, isTrue);
      expect(allocs[2].isPaid, isFalse);
      expect(allocs[3].isPaid, isFalse);
    });

    test('blank remaining cell keeps contract active with 0 OPENING_PAID', () async {
      final workbook = Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['عقود التقسيط'];
      sheet.appendRow([
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('إجمالي العقد'),
        TextCellValue('المقدم'),
        TextCellValue('نسبة الفائدة'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('المتبقي الحالي'),
      ]);
      sheet.appendRow([
        TextCellValue('01099988877'),
        TextCellValue('عبدالرحمن أحمد'),
        IntCellValue(10000),
        IntCellValue(2000),
        IntCellValue(0),
        IntCellValue(4),
        TextCellValue(''),
      ]);
      final bytes = Uint8List.fromList(workbook.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      final result = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(result.installmentsAdded, 1);
      expect(result.installmentPaymentsAdded, 0);
      final contract = await db.select(db.customerInstallments).getSingle();
      expect(contract.status, 'active');
      expect(contract.remainingPiasters, 800000);
    });

    test('imports totalAfterInterest, firstDueDate, and waivedAmount cleanly without violating payment_method CHECK', () async {
      final workbook = Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['عقود التقسيط'];
      sheet.appendRow([
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('إجمالي الفاتورة'),
        TextCellValue('المقدم'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('المبلغ بعد النسبة (ج.م - اختياري)'),
        TextCellValue('تاريخ أول قسط (اختياري)'),
        TextCellValue('خصم / سماح (ج.م - اختياري)'),
        TextCellValue('المتبقي الحالي'),
      ]);
      sheet.appendRow([
        TextCellValue('01055566677'),
        TextCellValue('سعيد محمود'),
        IntCellValue(10000), // cash total = 1,000,000 piasters
        IntCellValue(2000),  // down = 200,000 -> principal = 800,000
        IntCellValue(4),
        IntCellValue(11600), // after interest = 1,160,000 -> interest = 160,000 (20% of 800k = 2000 bp)
        TextCellValue('2026-12-10'),
        IntCellValue(100),   // waiver = 10,000 piasters
        TextCellValue(''),   // blank remaining -> financedTotal (960,000) - waiver (10,000) = 950,000
      ]);

      final bytes = Uint8List.fromList(workbook.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(preview.errorCount, 0);
      expect(preview.newInstallments.length, 1);

      final result = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(result.installmentsAdded, 1);

      final contract = await db.select(db.customerInstallments).getSingle();
      expect(contract.interestBp, 2000);
      expect(contract.remainingPiasters, 950000);
      expect(contract.endDate, DateTime(2027, 3, 10));

      final payments = await db.select(db.installmentPayments).get();
      expect(
        payments.any((p) =>
            p.receiptNumber == 'INTEREST_WAIVER' &&
            p.paymentMethod == 'cash' &&
            p.amountPiasters == 10000),
        isTrue,
      );
    });

    test('warns and skips duplicate contractId on re-import of the same installments sheet', () async {
      final workbook = Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['عقود التقسيط'];
      sheet.appendRow([
        TextCellValue('رقم العقد'),
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('إجمالي الفاتورة'),
        TextCellValue('المقدم'),
        TextCellValue('نسبة الفائدة'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('المتبقي الحالي'),
      ]);
      sheet.appendRow([
        TextCellValue('DUP-C-01'),
        TextCellValue('01077788899'),
        TextCellValue('طارق حسن'),
        IntCellValue(5000),
        IntCellValue(1000),
        IntCellValue(0),
        IntCellValue(4),
        TextCellValue(''),
      ]);

      final bytes = Uint8List.fromList(workbook.encode()!);
      final firstPreview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(firstPreview.warningCount, 0);
      final firstRes = await service.executeWorkbookImport(
        preview: firstPreview,
        userId: 'admin-1',
      );
      expect(firstRes.installmentsAdded, 1);

      // Re-import the exact same workbook -> warning issued and duplicate skipped
      final secondPreview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(secondPreview.warningCount, greaterThan(0));
      final secondRes = await service.executeWorkbookImport(
        preview: secondPreview,
        userId: 'admin-1',
      );
      expect(secondRes.installmentsAdded, 0);
      final allContracts = await db.select(db.customerInstallments).get();
      expect(allContracts.length, 1);
    });

    test('warns when interestPercent is between 0 and 1 (likely Excel % format)', () async {
      final workbook = Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['عقود التقسيط'];
      sheet.appendRow([
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('إجمالي الفاتورة'),
        TextCellValue('المقدم'),
        TextCellValue('نسبة الفائدة'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('المتبقي الحالي'),
      ]);
      sheet.appendRow([
        TextCellValue('01066677788'),
        TextCellValue('محمود سامي'),
        IntCellValue(5000),
        IntCellValue(1000),
        DoubleCellValue(0.2),
        IntCellValue(4),
        TextCellValue(''),
      ]);

      final bytes = Uint8List.fromList(workbook.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(preview.errorCount, 0);
      expect(preview.warningCount, greaterThan(0));
      expect(
        preview.issues.any(
          (i) =>
              i.severity == ExcelIssueSeverity.warning &&
              i.message.contains('نسبة الفائدة أقل من 1%'),
        ),
        isTrue,
      );
    });

    test('exportFullWorkbook includes firstDueDate and waiver columns and labels INTEREST_WAIVER clearly', () async {
      final now = DateTime(2026, 12, 1);
      await db.into(db.customers).insert(CustomersCompanion.insert(
            id: 'cust-exp-1',
            branchId: 'b1',
            name: 'عميل تصدير',
            phone: '01011223344',
            createdAt: now,
            updatedAt: now,
          ));
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-exp-1',
              branchId: 'b1',
              saleId: 'sale-exp-1',
              customerId: 'cust-exp-1',
              totalPiasters: 500000,
              downPaymentPiasters: const drift.Value(100000),
              principalPiasters: 400000,
              interestBp: 0,
              monthlyAmountPiasters: 100000,
              remainingPiasters: 380000,
              durationMonths: 4,
              startDate: now,
              endDate: DateTime(2027, 3, 15),
              createdBy: 'admin-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(AppMetaCompanion.insert(
            key: 'installment_promissory_notes',
            value: '{"v":1,"inst-exp-1":{"firstDueDate":"2026-12-15T00:00:00.000"}}',
            updatedAt: now,
          ));
      await db.into(db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: 'pay-waive-1',
              branchId: 'b1',
              customerInstallmentId: 'inst-exp-1',
              amountPiasters: 20000,
              paymentMethod: 'cash',
              paidAt: now,
              receiptNumber: const drift.Value('INTEREST_WAIVER'),
              recordedBy: 'admin-1',
              createdAt: now,
              updatedAt: now,
            ),
          );

      final exported = await service.buildFullWorkbookBytes();
      final decoded = Excel.decodeBytes(exported.bytes);

      final instSheet = decoded[ExcelWorkbookService.sheetInstallments];
      final instHeaders = instSheet.rows.first.map((c) => c?.value?.toString() ?? '').toList();
      expect(instHeaders.length, 21);
      expect(instHeaders[19], 'تاريخ أول قسط');
      expect(instHeaders[20], 'خصم السماح / الإعفاء (ج.م)');

      final instRow = instSheet.rows[1].map((c) => c?.value?.toString() ?? '').toList();
      expect(instRow[19], '2026-12-15');
      expect(double.parse(instRow[20]), 200.0);

      final paySheet = decoded[ExcelWorkbookService.sheetInstallmentPayments];
      final payRow = paySheet.rows[1].map((c) => c?.value?.toString() ?? '').toList();
      expect(payRow[4], 'خصم سماح / إعفاء');
    });

    test('supports new and legacy column names and warns when interestPercent conflicts with totalAfterInterest', () async {
      final workbook = Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['عقود التقسيط'];
      sheet.appendRow([
        TextCellValue('هاتف العميل'),
        TextCellValue('اسم العميل'),
        TextCellValue('أصل المبلغ قبل التقسيط / الكاش (ج.م)'),
        TextCellValue('المقدم (ج.م)'),
        TextCellValue('نسبة الفائدة (%)'),
        TextCellValue('عدد الأقساط'),
        TextCellValue('الإجمالي بعد الفائدة (ج.م - اختياري يغني عن النسبة)'),
        TextCellValue('المتبقي الحالي (ج.م)'),
      ]);
      sheet.appendRow([
        TextCellValue('01088899900'),
        TextCellValue('كريم فؤاد'),
        IntCellValue(10000), // cash = 1,000,000
        IntCellValue(2000),  // down = 200,000 -> principal = 800,000
        IntCellValue(10),    // 10% -> expected after interest = 10,800
        IntCellValue(4),
        IntCellValue(11600), // conflicts with 10% -> 20% effective (2000 bp)
        TextCellValue(''),
      ]);

      final bytes = Uint8List.fromList(workbook.encode()!);
      final preview = await service.analyzeMultiSheetWorkbook(bytes);
      expect(preview.errorCount, 0);
      expect(preview.newInstallments.length, 1);
      expect(
        preview.issues.any(
          (i) =>
              i.severity == ExcelIssueSeverity.warning &&
              i.message.contains('بقيمتين مختلفتين'),
        ),
        isTrue,
      );

      final res = await service.executeWorkbookImport(
        preview: preview,
        userId: 'admin-1',
      );
      expect(res.installmentsAdded, 1);
      final contract = await db.select(db.customerInstallments).getSingle();
      expect(contract.interestBp, 2000);
    });
  });
}
