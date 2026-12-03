import 'dart:convert';
import 'dart:math';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/installment_automation_settings_service.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

class _FakeMonsterAuth implements AuthLocalDataSource {
  UserModel _user = UserModel(
    id: 'admin',
    name: 'مدير النظام',
    email: 'admin@bay3ah.local',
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

Uint8List _encodeExcel(Excel excel) {
  final bytes = excel.encode();
  expect(bytes, isNotNull);
  return Uint8List.fromList(bytes!);
}

void main() {
  late AppDatabase db;
  late TxWriter tx;
  late BranchProvider bp;
  late ExcelWorkbookService service;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tx = TxWriter(db);
    bp = BranchProvider(db);
    service = ExcelWorkbookService(db, bp, tx);
  });

  tearDown(() async {
    await db.close();
  });

  group('Excel Import Monster Suite', () {
    test(
      'A) Full Multi-Sheet Round-Trip: Arabic numerals, phone normalization, 4 contract modes, multi-payments, waiver & expenses',
      () async {
        final excel = Excel.createExcel();
        excel.delete('Sheet1');

        // 1. المنتجات_والمخزون (Arabic-Indic numerals ١٢٠٫٥٠)
        final prodSheet = excel[ExcelWorkbookService.sheetProducts];
        prodSheet.appendRow([
          TextCellValue('اسم الصنف'),
          TextCellValue('التصنيف'),
          TextCellValue('كود الصنف (SKU)'),
          TextCellValue('المقاس'),
          TextCellValue('اللون'),
          TextCellValue('سعر التكلفة (ج.م)'),
          TextCellValue('سعر البيع (ج.م)'),
          TextCellValue('الكمية'),
          TextCellValue('حد الطلب'),
        ]);
        prodSheet.appendRow([
          TextCellValue('جاكيت شتوي مستورد'),
          TextCellValue('جواكت'),
          TextCellValue('JKT-AR-01'),
          TextCellValue('XL'),
          TextCellValue('زيتي'),
          TextCellValue('١٢٠٫٥٠'),
          TextCellValue('٢٥٠٫٠٠'),
          TextCellValue('١٥'),
          TextCellValue('٣'),
        ]);

        // 2. العملاء (missing leading zero + scientific notation)
        final custSheet = excel[ExcelWorkbookService.sheetCustomers];
        custSheet.appendRow([
          TextCellValue('هاتف العميل'),
          TextCellValue('اسم العميل'),
          TextCellValue('النوع'),
        ]);
        custSheet.appendRow([
          TextCellValue('1012345678'),
          TextCellValue('محمد علي'),
          TextCellValue('قطاعي'),
        ]);
        custSheet.appendRow([
          TextCellValue('1.098765432E+9'),
          TextCellValue('سارة حسن'),
          TextCellValue('جملة'),
        ]);

        // 3. الموردين
        final supSheet = excel[ExcelWorkbookService.sheetSuppliers];
        supSheet.appendRow([
          TextCellValue('اسم المورد'),
          TextCellValue('الهاتف'),
          TextCellValue('الشركة'),
          TextCellValue('الرصيد المستحق (ج.م)'),
        ]);
        supSheet.appendRow([
          TextCellValue('مورد النيل'),
          TextCellValue('01122334455'),
          TextCellValue('شركة النيل للملابس'),
          DoubleCellValue(1500.0),
        ]);

        // 4. عقود_التقسيط (Types 1, 2, 3)
        final instSheet = excel[ExcelWorkbookService.sheetInstallments];
        instSheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('هاتف العميل'),
          TextCellValue('اسم العميل'),
          TextCellValue('أصل المبلغ قبل التقسيط / الكاش (ج.م)'),
          TextCellValue('المقدم (ج.م)'),
          TextCellValue('نسبة الفائدة (%)'),
          TextCellValue('عدد الأقساط'),
          TextCellValue('دورية السداد (أيام)'),
          TextCellValue('المتبقي الحالي (ج.م)'),
          TextCellValue('تاريخ البداية'),
          TextCellValue('الحالة'),
          TextCellValue('الإجمالي بعد الفائدة (ج.م - اختياري يغني عن النسبة)'),
          TextCellValue('تاريخ أول قسط (اختياري)'),
          TextCellValue('خصم / سماح (ج.م - اختياري)'),
        ]);
        // Type 1: standard % interest
        instSheet.appendRow([
          TextCellValue('C-M1'),
          TextCellValue('1012345678'),
          TextCellValue('محمد علي'),
          DoubleCellValue(2400),
          DoubleCellValue(400),
          DoubleCellValue(10),
          IntCellValue(4),
          IntCellValue(30),
          TextCellValue(''),
          TextCellValue('2026-06-01'),
          TextCellValue('نشط'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
        ]);
        // Type 2: principal + totalAfterInterest, interest % left blank
        instSheet.appendRow([
          TextCellValue('C-M2'),
          TextCellValue('1.098765432E+9'),
          TextCellValue('سارة حسن'),
          DoubleCellValue(2000),
          DoubleCellValue(0),
          TextCellValue(''),
          IntCellValue(4),
          IntCellValue(30),
          TextCellValue(''),
          TextCellValue('2026-06-01'),
          TextCellValue('نشط'),
          DoubleCellValue(2400),
          TextCellValue(''),
          TextCellValue(''),
        ]);
        // Type 3: principal + totalAfterInterest + waiver + custom firstDueDate
        instSheet.appendRow([
          TextCellValue('C-M3'),
          TextCellValue('01012345678'),
          TextCellValue('محمد علي'),
          DoubleCellValue(3000),
          DoubleCellValue(500),
          TextCellValue(''),
          IntCellValue(5),
          IntCellValue(30),
          TextCellValue(''),
          TextCellValue('2026-06-01'),
          TextCellValue('نشط'),
          DoubleCellValue(3000),
          TextCellValue('2026-07-15'),
          DoubleCellValue(100),
        ]);

        // 5. دفعات_التقسيط (multiple payments for C-M1)
        final paySheet = excel[ExcelWorkbookService.sheetInstallmentPayments];
        paySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
        ]);
        paySheet.appendRow([
          TextCellValue('C-M1'),
          TextCellValue('محمد علي'),
          TextCellValue('2026-06-15'),
          DoubleCellValue(300),
          TextCellValue('نقدي'),
          TextCellValue('R-101'),
        ]);
        paySheet.appendRow([
          TextCellValue('C-M1'),
          TextCellValue('محمد علي'),
          TextCellValue('2026-06-25'),
          DoubleCellValue(250),
          TextCellValue('نقدي'),
          TextCellValue('R-102'),
        ]);

        // 6. المصروفات
        final expSheet = excel[ExcelWorkbookService.sheetExpenses];
        expSheet.appendRow([
          TextCellValue('التاريخ'),
          TextCellValue('البند'),
          TextCellValue('التصنيف'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('الملاحظات'),
        ]);
        expSheet.appendRow([
          TextCellValue('2026-06-10'),
          TextCellValue('كهرباء'),
          TextCellValue('مصروف تشغيلي'),
          DoubleCellValue(350),
          TextCellValue('فاتورة شهر 6'),
        ]);

        final bytes = _encodeExcel(excel);
        final preview = await service.analyzeMultiSheetWorkbook(bytes);
        final errors = preview.issues
            .where((i) => i.severity == ExcelIssueSeverity.error)
            .toList();
        expect(errors, isEmpty, reason: 'Unexpected errors: $errors');

        final result = await service.executeWorkbookImport(
          preview: preview,
          userId: 'admin-monster',
        );
        expect(result.productsAdded, 1);
        expect(result.customersAdded, 2);
        expect(result.suppliersAdded, 1);
        expect(result.installmentsAdded, 3);
        expect(result.expensesAdded, 1);

        // Verify Arabic numerals product
        final variants = await db.select(db.productVariants).get();
        expect(variants.single.costPrice, 12050);
        expect(variants.single.sellPrice, 25000);
        expect(variants.single.quantity, 15);

        // Verify phone normalization (01012345678 and 01098765432)
        final customers = await db.select(db.customers).get();
        final phones = customers.map((c) => c.phone).toSet();
        expect(phones, contains('01012345678'));
        expect(phones, contains('01098765432'));

        // Verify supplier balance
        final suppliers = await db.select(db.suppliers).get();
        expect(suppliers.single.balance, 150000);

        // Verify contracts & waiver & custom firstDueDate
        final contracts = await db.select(db.customerInstallments).get();
        expect(contracts.length, 3);

        // C-M1: financed 2000 + 10% (200) = 2200 EGP (220000 piasters) - 550 paid = 165000 remaining
        // C-M2: totalAfterInterest 2400 (240000 piasters)
        // C-M3: totalAfterInterest 3000 - down 500 = 250000 financed, 100 EGP (10000 piasters) waiver
        final allPayments = await db.select(db.installmentPayments).get();
        final waivers = allPayments
            .where((p) => p.receiptNumber == 'INTEREST_WAIVER')
            .toList();
        expect(waivers.length, 1);
        expect(waivers.single.amountPiasters, 10000);
        expect(waivers.single.paymentMethod, 'cash');

        // Waiver must NOT create any cash_movements row
        final cashMovements = await db.select(db.cashMovements).get();
        expect(
          cashMovements.where((m) => m.amountPiasters == 10000),
          isEmpty,
        );

        // Verify custom firstDueDate stored in app_meta ('installment_promissory_notes') for C-M3
        final metaRow = await (db.select(
          db.appMeta,
        )..where((m) => m.key.equals('installment_promissory_notes')))
            .getSingleOrNull();
        expect(metaRow, isNotNull);
        final notesMap = jsonDecode(metaRow!.value) as Map<String, dynamic>;
        final hasCustomFirstDue = notesMap.values.any((v) {
          if (v is! Map<String, dynamic>) return false;
          final fdd = v['firstDueDate'] as String?;
          return fdd != null && fdd.startsWith('2026-07-15');
        });
        expect(hasCustomFirstDue, isTrue);

        // Type 4: Legacy column headers ('إجمالي العقد / الفاتورة (ج.م)' + 'المبلغ بعد النسبة (اختياري)')
        final legacyExcel = Excel.createExcel();
        legacyExcel.delete('Sheet1');
        final legacySheet = legacyExcel[ExcelWorkbookService.sheetInstallments];
        legacySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('هاتف العميل'),
          TextCellValue('اسم العميل'),
          TextCellValue('إجمالي العقد / الفاتورة (ج.م)'),
          TextCellValue('المقدم (ج.م)'),
          TextCellValue('نسبة الفائدة (%)'),
          TextCellValue('عدد الأقساط'),
          TextCellValue('المتبقي الحالي (ج.م)'),
          TextCellValue('تاريخ البداية'),
          TextCellValue('المبلغ بعد النسبة (اختياري)'),
        ]);
        legacySheet.appendRow([
          TextCellValue('C-LEGACY-1'),
          TextCellValue('01012345678'),
          TextCellValue('محمد علي'),
          DoubleCellValue(1500),
          DoubleCellValue(300),
          TextCellValue(''),
          IntCellValue(3),
          TextCellValue(''),
          TextCellValue('2026-06-05'),
          DoubleCellValue(1680),
        ]);
        final legacyPreview = await service.analyzeMultiSheetWorkbook(
          _encodeExcel(legacyExcel),
        );
        expect(
          legacyPreview.issues.where(
            (i) => i.severity == ExcelIssueSeverity.error,
          ),
          isEmpty,
        );
        final legacyRes = await service.executeWorkbookImport(
          preview: legacyPreview,
          userId: 'admin-monster',
        );
        expect(legacyRes.installmentsAdded, 1);

        final integrity = await db.customSelect('PRAGMA integrity_check').get();
        expect(integrity.first.read<String>('integrity_check'), 'ok');
      },
    );

    test(
      'B) Poison Row Protection: >100% interest and downPayment > total emit errors with zero partial DB inserts',
      () async {
        final excel = Excel.createExcel();
        excel.delete('Sheet1');
        final instSheet = excel[ExcelWorkbookService.sheetInstallments];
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
          TextCellValue('الإجمالي بعد الفائدة (ج.م - اختياري يغني عن النسبة)'),
        ]);
        // Poison 1: implied interest > 100% (cash=1000, down=0, afterInterest=5000 -> 400%!)
        instSheet.appendRow([
          TextCellValue('POISON-1'),
          TextCellValue('01055556666'),
          TextCellValue('عميل فاسد 1'),
          DoubleCellValue(1000),
          DoubleCellValue(0),
          TextCellValue(''),
          IntCellValue(6),
          TextCellValue(''),
          TextCellValue('2026-06-01'),
          DoubleCellValue(5000),
        ]);
        // Poison 2: down payment > total (cash=1000, down=1500)
        instSheet.appendRow([
          TextCellValue('POISON-2'),
          TextCellValue('01077778888'),
          TextCellValue('عميل فاسد 2'),
          DoubleCellValue(1000),
          DoubleCellValue(1500),
          DoubleCellValue(10),
          IntCellValue(6),
          TextCellValue(''),
          TextCellValue('2026-06-01'),
          TextCellValue(''),
        ]);

        final preview = await service.analyzeMultiSheetWorkbook(
          _encodeExcel(excel),
        );
        final errorIssues = preview.issues
            .where((i) => i.severity == ExcelIssueSeverity.error)
            .toList();
        expect(
          errorIssues.length,
          greaterThanOrEqualTo(2),
          reason: 'Issues: ${preview.issues.map((e) => "${e.severity}:${e.message}").join(" | ")}',
        );
        expect(preview.newInstallments, isEmpty);

        // Even if executed, zero poison contracts enter SQLite
        await service.executeWorkbookImport(
          preview: preview,
          userId: 'admin-monster',
        );
        final contracts = await db.select(db.customerInstallments).get();
        expect(contracts, isEmpty);
      },
    );

    test(
      'C) Duplicate Stress: 100 contracts + 300 payments re-imported stays at 100 contracts with duplicate warnings',
      () async {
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
        paySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
        ]);

        for (var i = 0; i < 100; i++) {
          final cRef = 'STRESS-C-$i';
          final phone = '010${(30000000 + i)}';
          final name = 'عميل ضغط $i';
          instSheet.appendRow([
            TextCellValue(cRef),
            TextCellValue(phone),
            TextCellValue(name),
            DoubleCellValue(1200),
            DoubleCellValue(200),
            DoubleCellValue(10),
            IntCellValue(5),
            TextCellValue(''),
            TextCellValue('2026-05-01'),
          ]);
          for (var p = 1; p <= 3; p++) {
            paySheet.appendRow([
              TextCellValue(cRef),
              TextCellValue(name),
              TextCellValue('2026-05-0${p + 1}'),
              DoubleCellValue(100),
              TextCellValue('نقدي'),
              TextCellValue('RCPT-$i-$p'),
            ]);
          }
        }

        final bytes = _encodeExcel(excel);

        // First import
        final preview1 = await service.analyzeMultiSheetWorkbook(bytes);
        final err1 = preview1.issues
            .where((i) => i.severity == ExcelIssueSeverity.error)
            .toList();
        expect(
          err1,
          isEmpty,
          reason: 'Errors: ${err1.map((e) => e.message).join(" | ")}',
        );
        final res1 = await service.executeWorkbookImport(
          preview: preview1,
          userId: 'admin-monster',
        );
        expect(res1.installmentsAdded, 100);
        expect(res1.installmentPaymentsAdded, 300);

        // Second import of exact same file
        final preview2 = await service.analyzeMultiSheetWorkbook(bytes);
        final dupWarnings = preview2.issues
            .where((i) => i.severity == ExcelIssueSeverity.warning)
            .toList();
        expect(dupWarnings, isNotEmpty);

        final res2 = await service.executeWorkbookImport(
          preview: preview2,
          userId: 'admin-monster',
        );
        expect(res2.installmentsAdded, 0);

        final totalContracts = await db.select(db.customerInstallments).get();
        expect(totalContracts.length, 100);
      },
    );

    test(
      'D) Export -> Analyze Round-Trip: buildFullWorkbookBytes re-analyzes with 0 errors and detects existing contracts',
      () async {
        // Seed minimal contract + customer via import first
        final seedExcel = Excel.createExcel();
        seedExcel.delete('Sheet1');
        final instSheet = seedExcel[ExcelWorkbookService.sheetInstallments];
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
          TextCellValue('RT-100'),
          TextCellValue('01234567890'),
          TextCellValue('عميل تصدير'),
          DoubleCellValue(2000),
          DoubleCellValue(500),
          DoubleCellValue(10),
          IntCellValue(5),
          TextCellValue(''),
          TextCellValue('2026-04-01'),
        ]);
        final seedPreview = await service.analyzeMultiSheetWorkbook(
          _encodeExcel(seedExcel),
        );
        await service.executeWorkbookImport(
          preview: seedPreview,
          userId: 'admin-monster',
        );

        final exported = await service.buildFullWorkbookBytes();
        expect(exported.bytes, isNotEmpty);

        final rePreview = await service.analyzeMultiSheetWorkbook(
          exported.bytes,
        );
        final errorIssues = rePreview.issues
            .where((i) => i.severity == ExcelIssueSeverity.error)
            .toList();
        expect(errorIssues, isEmpty, reason: 'Export round-trip errors: $errorIssues');
        expect(
          rePreview.issues.any(
            (i) => i.severity == ExcelIssueSeverity.warning,
          ) ||
              rePreview.customerConflicts.isNotEmpty ||
              rePreview.productConflicts.isNotEmpty,
          isTrue,
          reason:
              'Expected duplicate/conflict detection on re-analyze. '
              'issues=${rePreview.issues.map((e) => e.message).toList()}, '
              'newInst=${rePreview.newInstallments.length}',
        );
      },
    );

    test(
      'E) Corrupt/Empty File Protection: returns friendly Arabic error via friendlyErrorMessage without crashing',
      () async {
        final emptyBytes = Uint8List(0);
        Object? caughtEmpty;
        try {
          await service.analyzeMultiSheetWorkbook(emptyBytes);
        } catch (e) {
          caughtEmpty = e;
        }
        expect(caughtEmpty, isNotNull);
        final emptyMsg = ExcelWorkbookService.friendlyErrorMessage(
          caughtEmpty!,
          'تعذر قراءة الملف',
        );
        expect(emptyMsg.trim(), isNotEmpty);

        final rng = Random(42);
        final garbageBytes = Uint8List.fromList(
          List.generate(512, (_) => rng.nextInt(256)),
        );
        Object? caughtGarbage;
        try {
          await service.analyzeMultiSheetWorkbook(garbageBytes);
        } catch (e) {
          caughtGarbage = e;
        }
        expect(caughtGarbage, isNotNull);
        final garbageMsg = ExcelWorkbookService.friendlyErrorMessage(
          caughtGarbage!,
          'ملف الإكسيل تالف أو غير صالح',
        );
        expect(garbageMsg.trim(), isNotEmpty);
      },
    );

    test(
      'F) Property-Based Fuzz Oracle: 100 random contracts (Random(2026)) with mixed Arabic/English/comma/serial formats match DB & schedule within <=1 piaster',
      () async {
        const arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
        String toArabicNum(String input) {
          final sb = StringBuffer();
          for (var i = 0; i < input.length; i++) {
            final ch = input[i];
            final code = ch.codeUnitAt(0);
            if (code >= 48 && code <= 57) {
              sb.write(arabicDigits[code - 48]);
            } else if (ch == '.') {
              sb.write('٫');
            } else {
              sb.write(ch);
            }
          }
          return sb.toString();
        }

        String withThousandsComma(String numStr) {
          final parts = numStr.split('.');
          final intPart = parts[0];
          if (intPart.length <= 3) return numStr;
          final prefix = intPart.substring(0, intPart.length - 3);
          final suffix = intPart.substring(intPart.length - 3);
          return parts.length > 1
              ? '$prefix,$suffix.${parts[1]}'
              : '$prefix,$suffix';
        }

        CellValue formatAmountCell(int piasters, int styleIdx) {
          final egpStr = (piasters / 100.0).toStringAsFixed(2);
          switch (styleIdx % 4) {
            case 0:
              return DoubleCellValue(piasters / 100.0);
            case 1:
              return TextCellValue(toArabicNum(egpStr));
            case 2:
              return TextCellValue(withThousandsComma(egpStr));
            default:
              return TextCellValue(egpStr);
          }
        }

        CellValue formatDateCell(DateTime dt, int styleIdx) {
          switch (styleIdx % 3) {
            case 0:
              final y = dt.year.toString().padLeft(4, '0');
              final m = dt.month.toString().padLeft(2, '0');
              final d = dt.day.toString().padLeft(2, '0');
              return TextCellValue('$y-$m-$d');
            case 1:
              final y = dt.year.toString().padLeft(4, '0');
              final m = dt.month.toString().padLeft(2, '0');
              final d = dt.day.toString().padLeft(2, '0');
              return TextCellValue('$d/$m/$y');
            default:
              // Excel serial date (days since 1899-12-30)
              final serial = dt.difference(DateTime(1899, 12, 30)).inDays;
              return IntCellValue(serial);
          }
        }

        final rng = Random(2026);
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
          TextCellValue('الإجمالي بعد الفائدة (ج.م - اختياري يغني عن النسبة)'),
          TextCellValue('خصم / سماح (ج.م - اختياري)'),
        ]);
        paySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
        ]);

        final expectedByRef = <String, ({
          int totalPiasters,
          int downPiasters,
          int remainingPiasters,
        })>{};

        for (var i = 0; i < 100; i++) {
          final cRef = 'FUZZ-C-$i';
          final phone = '010${(50000000 + i)}';
          final name = 'عميل عشوائي $i';

          // 100.00 .. 5000.00 EGP in piasters (10000 .. 500000)
          final totalCashPiasters = 10000 + rng.nextInt(490001);
          // 0 .. 40% down payment
          final downPct = rng.nextInt(41);
          final downPiasters = (totalCashPiasters * downPct) ~/ 100;
          final principal = totalCashPiasters - downPiasters;
          final duration = 1 + rng.nextInt(48);
          final startDate = DateTime(2026, 1, 1).add(Duration(days: rng.nextInt(150)));

          final useAfterInterest = rng.nextBool();
          int? afterInterestPiasters;
          int interestPct = 0;
          int interestAmount;
          if (useAfterInterest) {
            // Implied interest 0..80% of principal
            final impliedPct = rng.nextInt(81);
            interestAmount = (principal * impliedPct) ~/ 100;
            afterInterestPiasters = totalCashPiasters + interestAmount;
          } else {
            // Interest 1..80% (or 0%)
            interestPct = rng.nextBool() ? 0 : (1 + rng.nextInt(80));
            interestAmount = (principal * interestPct * 100 / 10000).round();
          }

          final financedTotal = principal + interestAmount;
          final expectedTotalPiasters = totalCashPiasters;

          // Random waiver 0..15% of financedTotal
          final waiverPct = rng.nextInt(16);
          final waiverPiasters = (financedTotal * waiverPct) ~/ 100;
          final afterWaiver = (financedTotal - waiverPiasters).clamp(0, financedTotal);

          // Either put payments in دفعات_التقسيط or provide explicit المتبقي الحالي
          final usePaymentsSheet = rng.nextBool();
          int sheetPaySum = 0;
          int expectedRemaining;
          CellValue remainingCell = TextCellValue('');

          if (usePaymentsSheet && afterWaiver > 200) {
            final payCount = 1 + rng.nextInt(2);
            for (var p = 0; p < payCount; p++) {
              final avail = afterWaiver - sheetPaySum;
              if (avail <= 100) break;
              final payAmt = 100 + rng.nextInt((avail ~/ 2).clamp(1, avail));
              sheetPaySum += payAmt;
              paySheet.appendRow([
                TextCellValue(cRef),
                TextCellValue(name),
                formatDateCell(startDate.add(Duration(days: (p + 1) * 10)), i + p),
                formatAmountCell(payAmt, i + p),
                TextCellValue('نقدي'),
                TextCellValue('FZ-$i-$p'),
              ]);
            }
            expectedRemaining = (afterWaiver - sheetPaySum).clamp(0, financedTotal);
          } else {
            final paidPct = rng.nextInt(51);
            final paidAmt = (afterWaiver * paidPct) ~/ 100;
            expectedRemaining = (afterWaiver - paidAmt).clamp(0, financedTotal);
            remainingCell = formatAmountCell(expectedRemaining, i + 2);
          }

          expectedByRef[cRef] = (
            totalPiasters: expectedTotalPiasters,
            downPiasters: downPiasters,
            remainingPiasters: expectedRemaining,
          );

          instSheet.appendRow([
            TextCellValue(cRef),
            TextCellValue(phone),
            TextCellValue(name),
            formatAmountCell(totalCashPiasters, i),
            formatAmountCell(downPiasters, i + 1),
            useAfterInterest
                ? TextCellValue('')
                : (i % 3 == 0
                      ? TextCellValue(toArabicNum('$interestPct'))
                      : IntCellValue(interestPct)),
            IntCellValue(duration),
            remainingCell,
            formatDateCell(startDate, i),
            useAfterInterest
                ? formatAmountCell(afterInterestPiasters!, i + 3)
                : TextCellValue(''),
            waiverPiasters > 0
                ? formatAmountCell(waiverPiasters, i + 1)
                : TextCellValue(''),
          ]);
        }

        final bytes = _encodeExcel(excel);
        final preview = await service.analyzeMultiSheetWorkbook(bytes);
        final errorIssues = preview.issues
            .where((iss) => iss.severity == ExcelIssueSeverity.error)
            .toList();
        expect(
          errorIssues,
          isEmpty,
          reason: 'Fuzz Oracle errors: ${errorIssues.map((e) => e.message).join(" | ")}',
        );
        expect(preview.newInstallments.length, 100);

        final importResult = await service.executeWorkbookImport(
          preview: preview,
          userId: 'admin-fuzz-oracle',
        );
        expect(importResult.installmentsAdded, 100);

        // Map migratedContractId -> DB contract
        final metaRow = await (db.select(
          db.appMeta,
        )..where((m) => m.key.equals('installment_promissory_notes')))
            .getSingle();
        final notesMap = jsonDecode(metaRow.value) as Map<String, dynamic>;
        final dbIdByRef = <String, String>{};
        for (final entry in notesMap.entries) {
          if (entry.value is Map) {
            final ref = (entry.value as Map)['migratedContractId'] as String?;
            if (ref != null) dbIdByRef[ref] = entry.key;
          }
        }
        expect(dbIdByRef.length, 100);

        final allContracts = await db.select(db.customerInstallments).get();
        final contractById = {for (final c in allContracts) c.id: c};
        final allPayments = await db.select(db.installmentPayments).get();

        for (final entry in expectedByRef.entries) {
          final dbId = dbIdByRef[entry.key]!;
          final row = contractById[dbId]!;
          final exp = entry.value;

          expect(row.remainingPiasters, greaterThanOrEqualTo(0));
          expect(
            (row.totalPiasters - exp.totalPiasters).abs(),
            lessThanOrEqualTo(1),
            reason:
                'totalPiasters mismatch for ${entry.key}: '
                'dbTotal=${row.totalPiasters}, expTotal=${exp.totalPiasters}, '
                'dbDown=${row.downPaymentPiasters}, expDown=${exp.downPiasters}, '
                'dbRem=${row.remainingPiasters}, expRem=${exp.remainingPiasters}',
          );
          expect(
            (row.downPaymentPiasters - exp.downPiasters).abs(),
            lessThanOrEqualTo(1),
            reason: 'downPaymentPiasters mismatch for ${entry.key}',
          );
          expect(
            (row.remainingPiasters - exp.remainingPiasters).abs(),
            lessThanOrEqualTo(1),
            reason: 'remainingPiasters mismatch for ${entry.key}',
          );

          // Verify buildScheduleWithReschedule matches contract commitment
          final entity = CustomerInstallmentEntity(
            id: row.id,
            branchId: row.branchId,
            saleId: row.saleId,
            customerId: row.customerId,
            planId: row.planId,
            totalPiasters: row.totalPiasters,
            downPaymentPiasters: row.downPaymentPiasters,
            principalPiasters: row.principalPiasters,
            interestBp: row.interestBp,
            monthlyAmountPiasters: row.monthlyAmountPiasters,
            remainingPiasters: row.remainingPiasters,
            durationMonths: row.durationMonths,
            startDate: row.startDate,
            endDate: row.endDate,
            status: row.status,
            createdBy: row.createdBy,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
          );
          final contractPayments = allPayments
              .where((p) => p.customerInstallmentId == row.id)
              .map(
                (p) => InstallmentPaymentEntity(
                  id: p.id,
                  branchId: p.branchId,
                  customerInstallmentId: p.customerInstallmentId,
                  amountPiasters: p.amountPiasters,
                  paymentMethod: p.paymentMethod,
                  paidAt: p.paidAt,
                  receiptNumber: p.receiptNumber,
                  notes: p.notes,
                  recordedBy: p.recordedBy,
                  createdAt: p.createdAt,
                  updatedAt: p.updatedAt,
                ),
              )
              .toList();

          final built = InstallmentCalculator.buildScheduleWithReschedule(
            contract: entity,
            payments: contractPayments,
          );
          final scheduleSum = built.schedule.fold<int>(
            0,
            (s, e) => s + e.amountPiasters,
          );
          final interestFromBp =
              (row.principalPiasters * row.interestBp) ~/ 10000;
          final waiverSum = contractPayments
              .where(
                (p) =>
                    p.receiptNumber == 'INTEREST_WAIVER' ||
                    p.paymentMethod == 'waiver',
              )
              .fold<int>(0, (s, p) => s + p.amountPiasters);
          expect(
            (scheduleSum -
                    (row.principalPiasters + interestFromBp - waiverSum))
                .abs(),
            lessThanOrEqualTo(1),
          );
        }

        final integrity = await db.customSelect('PRAGMA integrity_check').get();
        expect(integrity.first.read<String>('integrity_check'), 'ok');
      },
    );

    test(
      'استيراد دفعة بزيادة مع توجيه الزيادة (التالي) يخصم الفائض من القسط #2 ويُبقي #4 كاملاً ويُصدّر عمود توجيه الزيادة نظيفاً',
      () async {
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
          TextCellValue('EXC-NEXT-1'),
          TextCellValue('01099887766'),
          TextCellValue('عميل توجيه الزيادة'),
          DoubleCellValue(400),
          DoubleCellValue(0),
          DoubleCellValue(0),
          IntCellValue(4),
          DoubleCellValue(250),
          TextCellValue('2026-01-01'),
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
        paySheet.appendRow([
          TextCellValue('EXC-NEXT-1'),
          TextCellValue('عميل توجيه الزيادة'),
          TextCellValue('2026-02-01'),
          DoubleCellValue(150),
          TextCellValue('نقدي'),
          TextCellValue('REC-NEXT-1'),
          TextCellValue('دفعة بزيادة'),
          TextCellValue('التالي'),
        ]);

        final bytes = _encodeExcel(excel);
        final preview = await service.analyzeMultiSheetWorkbook(bytes);
        final errorIssues = preview.issues
            .where((iss) => iss.severity == ExcelIssueSeverity.error)
            .toList();
        expect(
          errorIssues,
          isEmpty,
          reason: errorIssues.map((e) => e.message).join(' | '),
        );

        final importResult = await service.executeWorkbookImport(
          preview: preview,
          userId: 'admin-excess-test',
        );
        expect(importResult.installmentsAdded, 1);

        final contracts = await db.select(db.customerInstallments).get();
        expect(contracts.length, 1);
        final row = contracts.single;

        final payments = await db.select(db.installmentPayments).get();
        expect(payments.length, 1);
        expect(payments.single.notes, contains('[EXCESS_TO_NEXT]'));

        final entity = CustomerInstallmentEntity(
          id: row.id,
          branchId: row.branchId,
          saleId: row.saleId,
          customerId: row.customerId,
          planId: row.planId,
          totalPiasters: row.totalPiasters,
          downPaymentPiasters: row.downPaymentPiasters,
          principalPiasters: row.principalPiasters,
          interestBp: row.interestBp,
          monthlyAmountPiasters: row.monthlyAmountPiasters,
          remainingPiasters: row.remainingPiasters,
          durationMonths: row.durationMonths,
          startDate: row.startDate,
          endDate: row.endDate,
          status: row.status,
          createdBy: row.createdBy,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
        );
        final paymentEntities = payments
            .map(
              (p) => InstallmentPaymentEntity(
                id: p.id,
                branchId: p.branchId,
                customerInstallmentId: p.customerInstallmentId,
                amountPiasters: p.amountPiasters,
                paymentMethod: p.paymentMethod,
                paidAt: p.paidAt,
                receiptNumber: p.receiptNumber,
                notes: p.notes,
                recordedBy: p.recordedBy,
                createdAt: p.createdAt,
                updatedAt: p.updatedAt,
              ),
            )
            .toList();

        final built = InstallmentCalculator.buildScheduleWithReschedule(
          contract: entity,
          payments: paymentEntities,
        );
        final allocations = InstallmentCalculator.allocatePaymentsToSchedule(
          schedule: built.schedule,
          payments: paymentEntities,
        );
        expect(allocations.length, 4);
        expect(allocations[0].remainingPiasters, 0);
        expect(allocations[1].remainingPiasters, 5000);
        expect(allocations[1].paidFromExcessPiasters, 5000);
        expect(allocations[2].remainingPiasters, 10000);
        expect(allocations[3].remainingPiasters, 10000);

        final exported = await service.buildFullWorkbookBytes();
        final exportedExcel = Excel.decodeBytes(exported.bytes);
        final exportedPaySheet =
            exportedExcel.tables[ExcelWorkbookService.sheetInstallmentPayments]!;
        expect(
          exportedPaySheet.rows.first[7]?.value.toString(),
          'توجيه الزيادة',
        );
        expect(
          exportedPaySheet.rows[1][6]?.value.toString(),
          'دفعة بزيادة',
        );
        expect(
          exportedPaySheet.rows[1][7]?.value.toString(),
          'القسط التالي',
        );
      },
    );

    test(
      'منع تكرار دفعات التقسيط عند إعادة الاستيراد مع السماح بإضافة الدفعات الجديدة فقط',
      () async {
        Uint8List buildWorkbook(List<List<CellValue>> paymentRows) {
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
            TextCellValue('EXC-DUP-PAY-1'),
            TextCellValue('01055667788'),
            TextCellValue('عميل منع التكرار'),
            DoubleCellValue(6000),
            DoubleCellValue(0),
            DoubleCellValue(0),
            IntCellValue(5),
            DoubleCellValue(3600),
            TextCellValue('2026-09-01'),
          ]);

          paySheet.appendRow([
            TextCellValue('رقم العقد'),
            TextCellValue('اسم العميل'),
            TextCellValue('تاريخ الدفع'),
            TextCellValue('المبلغ (ج.م)'),
            TextCellValue('طريقة الدفع'),
            TextCellValue('رقم الإيصال'),
          ]);
          for (final r in paymentRows) {
            paySheet.appendRow(r);
          }
          return _encodeExcel(excel);
        }

        final twoPayments = <List<CellValue>>[
          [
            TextCellValue('EXC-DUP-PAY-1'),
            TextCellValue('عميل منع التكرار'),
            TextCellValue('2026-10-01'),
            DoubleCellValue(1200),
            TextCellValue('نقدي'),
            TextCellValue('REC-DUP-1'),
          ],
          [
            TextCellValue('EXC-DUP-PAY-1'),
            TextCellValue('عميل منع التكرار'),
            TextCellValue('2026-11-01'),
            DoubleCellValue(1200),
            TextCellValue('نقدي'),
            TextCellValue('REC-DUP-2'),
          ],
        ];

        // 1) First import: 1 contract + 2 payments
        final bytes1 = buildWorkbook(twoPayments);
        final preview1 = await service.analyzeMultiSheetWorkbook(bytes1);
        expect(
          preview1.issues.where((i) => i.severity == ExcelIssueSeverity.error),
          isEmpty,
        );
        final res1 = await service.executeWorkbookImport(
          preview: preview1,
          userId: 'admin-dup-test',
        );
        expect(res1.installmentsAdded, 1);
        expect(res1.installmentPaymentsAdded, 2);

        final contractsAfter1 = await db.select(db.customerInstallments).get();
        expect(contractsAfter1.length, 1);
        final remainingAfter1 = contractsAfter1.first.remainingPiasters;
        expect(remainingAfter1, 360000); // 6000 - 2400 = 3600 EGP
        final paysAfter1 = await db.select(db.installmentPayments).get();
        expect(paysAfter1.length, 2);

        // 2) Re-import the exact same file: warning issued, 0 payments added, remaining unchanged
        final preview2 = await service.analyzeMultiSheetWorkbook(bytes1);
        expect(
          preview2.issues.any(
            (i) =>
                i.entity == ExcelImportEntity.installmentPayments &&
                i.severity == ExcelIssueSeverity.warning &&
                i.message.contains('لمنع التكرار'),
          ),
          isTrue,
        );
        final res2 = await service.executeWorkbookImport(
          preview: preview2,
          userId: 'admin-dup-test',
        );
        expect(res2.installmentsAdded, 0);
        expect(res2.installmentPaymentsAdded, 0);

        final paysAfter2 = await db.select(db.installmentPayments).get();
        expect(paysAfter2.length, 2);
        final contractsAfter2 = await db.select(db.customerInstallments).get();
        expect(contractsAfter2.first.remainingPiasters, remainingAfter1);

        // 3) Third import with a new 3rd payment (2026-12-01): only 1 payment added -> total 3
        final bytes3 = buildWorkbook([
          ...twoPayments,
          [
            TextCellValue('EXC-DUP-PAY-1'),
            TextCellValue('عميل منع التكرار'),
            TextCellValue('2026-12-01'),
            DoubleCellValue(1200),
            TextCellValue('نقدي'),
            TextCellValue('REC-DUP-3'),
          ],
        ]);
        final preview3 = await service.analyzeMultiSheetWorkbook(bytes3);
        final res3 = await service.executeWorkbookImport(
          preview: preview3,
          userId: 'admin-dup-test',
        );
        expect(res3.installmentsAdded, 0);
        expect(res3.installmentPaymentsAdded, 1);

        final paysAfter3 = await db.select(db.installmentPayments).get();
        expect(paysAfter3.length, 3);
        final contractsAfter3 = await db.select(db.customerInstallments).get();
        expect(contractsAfter3.first.remainingPiasters, 240000);
      },
    );

    test(
      'دعم ExcelConflictAction.skip و update لتعارض دفعة تقسيط مسجلة مسبقاً وتعديل المتبقي بالفرق الدقيق',
      () async {
        Uint8List buildWb(double payAmountEgp, String note, String excessDir) {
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
            TextCellValue('EXC-UPD-PAY-1'),
            TextCellValue('01077889900'),
            TextCellValue('عميل تحديث الدفعة'),
            DoubleCellValue(6000),
            DoubleCellValue(0),
            DoubleCellValue(0),
            IntCellValue(5),
            DoubleCellValue(4800),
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
          paySheet.appendRow([
            TextCellValue('EXC-UPD-PAY-1'),
            TextCellValue('عميل تحديث الدفعة'),
            TextCellValue('2026-10-01'),
            DoubleCellValue(payAmountEgp),
            TextCellValue('نقدي'),
            TextCellValue('R-100'),
            TextCellValue(note),
            TextCellValue(excessDir),
          ]);
          return _encodeExcel(excel);
        }

        // 1) Initial import: 1,200 EGP with receipt R-100
        final bytes1 = buildWb(1200, 'دفعة أولى', '');
        final p1 = await service.analyzeMultiSheetWorkbook(bytes1);
        expect(
          p1.issues.where((i) => i.severity == ExcelIssueSeverity.error),
          isEmpty,
        );
        await service.executeWorkbookImport(preview: p1, userId: 'admin-upd');
        expect((await db.select(db.installmentPayments).get()).length, 1);
        expect(
          (await db.select(db.customerInstallments).get())
              .first
              .remainingPiasters,
          480000,
        );

        // 2) Re-import modified (1,500 EGP, R-100) with default skip
        final bytes2 = buildWb(1500, 'تعديل بالزيادة', 'التالي');
        final pSkip = await service.analyzeMultiSheetWorkbook(bytes2);
        expect(pSkip.installmentPaymentConflicts.length, 1);
        expect(
          pSkip.installmentPaymentConflicts.first.action,
          ExcelConflictAction.skip,
        );
        await service.executeWorkbookImport(
          preview: pSkip,
          userId: 'admin-upd',
        );
        final paysAfterSkip = await db.select(db.installmentPayments).get();
        expect(paysAfterSkip.length, 1);
        expect(paysAfterSkip.first.amountPiasters, 120000);
        expect(
          (await db.select(db.customerInstallments).get())
              .first
              .remainingPiasters,
          480000,
        );

        // 3) Re-import modified (1,500 EGP, R-100) with ExcelConflictAction.update
        final pUpdate = await service.analyzeMultiSheetWorkbook(bytes2);
        expect(pUpdate.installmentPaymentConflicts.length, 1);
        pUpdate.installmentPaymentConflicts.first.action =
            ExcelConflictAction.update;
        await service.executeWorkbookImport(
          preview: pUpdate,
          userId: 'admin-upd',
        );
        final paysAfterUpdate = await db.select(db.installmentPayments).get();
        expect(paysAfterUpdate.length, 1);
        expect(paysAfterUpdate.first.amountPiasters, 150000);
        expect(paysAfterUpdate.first.notes, contains('[EXCESS_TO_NEXT]'));
        // Remaining drops by exact delta (150,000 - 120,000 = 30,000): 480,000 -> 450,000
        expect(
          (await db.select(db.customerInstallments).get())
              .first
              .remainingPiasters,
          450000,
        );
      },
    );

    test(
      'ربط استيراد Excel بإعدادات التقسيط التلقائي: ترحيل فكة 10 ج.م (لآخر قسط وللقسط التالي) وتوجيه الزيادة للقسط التالي',
      () async {
        final sl = GetIt.instance;
        await sl.reset();
        addTearDown(sl.reset);

        final autoService = InstallmentAutomationSettingsService(db);
        sl.registerSingleton<InstallmentAutomationSettingsService>(autoService);

        Uint8List buildAutoWb({
          required String contractRef,
          required double totalEgp,
          double downPaymentEgp = 0,
          required double remainingEgp,
          required double payEgp,
        }) {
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
            TextCellValue(contractRef),
            TextCellValue('01088776655'),
            TextCellValue('عميل تلقائي $contractRef'),
            DoubleCellValue(totalEgp),
            DoubleCellValue(downPaymentEgp),
            DoubleCellValue(0),
            IntCellValue(3),
            DoubleCellValue(remainingEgp),
            TextCellValue('2026-09-01'),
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
            TextCellValue(contractRef),
            TextCellValue('عميل تلقائي $contractRef'),
            TextCellValue('2026-10-01'),
            DoubleCellValue(payEgp),
            TextCellValue('نقدي'),
            TextCellValue('REC-$contractRef'),
          ]);
          return _encodeExcel(excel);
        }

        Future<dynamic> buildFromDb(String migratedId) async {
          final metaRow = await (db.select(db.appMeta)
                ..where((t) => t.key.equals('installment_promissory_notes')))
              .getSingle();
          final metaMap = jsonDecode(metaRow.value) as Map<String, dynamic>;
          final entry = metaMap.entries.firstWhere(
            (e) =>
                e.value is Map &&
                (e.value as Map)['migratedContractId'] == migratedId,
          );
          final contractId = entry.key;
          final noteInfo = Map<String, dynamic>.from(entry.value as Map);
          final rawDef = (noteInfo['deferrals'] as List?) ?? const [];
          final deferrals = rawDef
              .whereType<Map>()
              .map(
                (m) => InstallmentDeferralRecord.fromMap(
                  Map<String, dynamic>.from(m),
                ),
              )
              .toList();
          final row = await (db.select(db.customerInstallments)
                ..where((t) => t.id.equals(contractId)))
              .getSingle();
          final pays = await (db.select(db.installmentPayments)
                ..where((t) => t.customerInstallmentId.equals(contractId)))
              .get();
          final entity = CustomerInstallmentEntity(
            id: row.id,
            branchId: row.branchId,
            saleId: row.saleId,
            customerId: row.customerId,
            totalPiasters: row.totalPiasters,
            downPaymentPiasters: row.downPaymentPiasters,
            principalPiasters: row.principalPiasters,
            interestBp: row.interestBp,
            monthlyAmountPiasters: row.monthlyAmountPiasters,
            remainingPiasters: row.remainingPiasters,
            durationMonths: row.durationMonths,
            startDate: row.startDate,
            endDate: row.endDate,
            status: row.status,
            createdBy: row.createdBy,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            deferrals: deferrals,
          );
          final payEntities = pays
              .map(
                (p) => InstallmentPaymentEntity(
                  id: p.id,
                  branchId: p.branchId,
                  customerInstallmentId: p.customerInstallmentId,
                  amountPiasters: p.amountPiasters,
                  paymentMethod: p.paymentMethod,
                  paidAt: p.paidAt,
                  receiptNumber: p.receiptNumber,
                  notes: p.notes,
                  recordedBy: p.recordedBy,
                  createdAt: p.createdAt,
                  updatedAt: p.updatedAt,
                ),
              )
              .toList();
          return InstallmentCalculator.buildScheduleWithReschedule(
            contract: entity,
            payments: payEntities,
          );
        }

        // 1) Underpayment by 10 EGP (1,000 paid on 1,010 due) with destination = last
        await autoService.save(
          const InstallmentAutomationSettings(
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            underpaymentDestination: InstallmentUnderpaymentDestination.last,
            smallRemainderThresholdPiasters: 1000, // 10 EGP
          ),
        );
        final wbLast = buildAutoWb(
          contractRef: 'EXC-AUTO-LAST',
          totalEgp: 3030, // 1,010 * 3
          remainingEgp: 2030,
          payEgp: 1000,
        );
        final pLast = await service.analyzeMultiSheetWorkbook(wbLast);
        await service.executeWorkbookImport(preview: pLast, userId: 'admin');
        final schedLast = await buildFromDb('EXC-AUTO-LAST');
        expect(schedLast.allocations[0].isPaid, isTrue);
        expect(schedLast.schedule[0].amountPiasters, 100000);
        expect(schedLast.schedule[1].amountPiasters, 101000);
        expect(schedLast.schedule[2].amountPiasters, 102000); // +10 EGP on last

        // 2) Underpayment by 10 EGP with destination = next
        await autoService.save(
          const InstallmentAutomationSettings(
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            underpaymentDestination: InstallmentUnderpaymentDestination.next,
            smallRemainderThresholdPiasters: 1000,
          ),
        );
        final wbNext = buildAutoWb(
          contractRef: 'EXC-AUTO-NEXT',
          totalEgp: 3030,
          remainingEgp: 2030,
          payEgp: 1000,
        );
        final pNext = await service.analyzeMultiSheetWorkbook(wbNext);
        await service.executeWorkbookImport(preview: pNext, userId: 'admin');
        final schedNext = await buildFromDb('EXC-AUTO-NEXT');
        expect(schedNext.allocations[0].isPaid, isTrue);
        expect(schedNext.schedule[0].amountPiasters, 100000);
        expect(schedNext.schedule[1].amountPiasters, 102000); // +10 EGP on next
        expect(schedNext.schedule[2].amountPiasters, 101000);

        // 3) Excess payment (1,500 on 1,000 due) with excessBehavior = next
        await autoService.save(
          const InstallmentAutomationSettings(
            excessBehavior: InstallmentExcessBehavior.next,
          ),
        );
        final wbExcess = buildAutoWb(
          contractRef: 'EXC-AUTO-EXCESS',
          totalEgp: 3000, // 1,000 * 3
          remainingEgp: 1500,
          payEgp: 1500,
        );
        final pExcess = await service.analyzeMultiSheetWorkbook(wbExcess);
        await service.executeWorkbookImport(preview: pExcess, userId: 'admin');
        final schedExcess = await buildFromDb('EXC-AUTO-EXCESS');
        expect(schedExcess.allocations[0].isPaid, isTrue);
        // 500 EGP excess deducted from installment #2 (50,000 remaining), #3 untouched (100,000)
        expect(schedExcess.allocations[1].remainingPiasters, 50000);
        expect(schedExcess.allocations[2].remainingPiasters, 100000);

        // 4) Edge case: remainingPiasters > totalPiasters - downPayment with payment does not throw ArgumentError
        await autoService.save(
          const InstallmentAutomationSettings(
            excessBehavior: InstallmentExcessBehavior.next,
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            smallRemainderThresholdPiasters: 1000,
          ),
        );
        final wbOverRem = buildAutoWb(
          contractRef: 'EXC-AUTO-OVER-REM',
          totalEgp: 3000,
          downPaymentEgp: 500,
          remainingEgp: 2800, // > total (3000) - downPayment (500) = 2500
          payEgp: 500,
        );
        final pOverRem = await service.analyzeMultiSheetWorkbook(wbOverRem);
        final resOverRem = await service.executeWorkbookImport(
          preview: pOverRem,
          userId: 'admin',
        );
        expect(resOverRem.installmentsAdded, 1);
        expect(resOverRem.installmentPaymentsAdded, 1);

        // 5) Excess [EXCESS_TO_NEXT] spillover leaves <= threshold remainder on #2 -> auto-merges it too
        await autoService.save(
          const InstallmentAutomationSettings(
            excessBehavior: InstallmentExcessBehavior.next,
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            underpaymentDestination: InstallmentUnderpaymentDestination.last,
            smallRemainderThresholdPiasters: 1000, // 10 EGP
          ),
        );
        final wbExcessSmallRem = buildAutoWb(
          contractRef: 'EXC-AUTO-EXCESS-SMALL-REM',
          totalEgp: 3000, // 1,000 * 3
          remainingEgp: 1010, // 3,000 - 1,990
          payEgp: 1990, // Pays #1 (1,000) + 990 onto #2 -> leaves 10 EGP on #2!
        );
        final pExcessSmallRem = await service.analyzeMultiSheetWorkbook(
          wbExcessSmallRem,
        );
        await service.executeWorkbookImport(
          preview: pExcessSmallRem,
          userId: 'admin',
        );
        final schedExcessSmallRem = await buildFromDb(
          'EXC-AUTO-EXCESS-SMALL-REM',
        );
        expect(schedExcessSmallRem.allocations[0].isPaid, isTrue);
        expect(schedExcessSmallRem.allocations[1].isPaid, isTrue);
        expect(schedExcessSmallRem.schedule[1].amountPiasters, 99000);
        expect(schedExcessSmallRem.schedule[2].amountPiasters, 101000);

        // 6) Existing contract payment import persists deferrals to DB (appMeta) after import
        await autoService.save(
          const InstallmentAutomationSettings(
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            underpaymentDestination: InstallmentUnderpaymentDestination.last,
            smallRemainderThresholdPiasters: 1000,
          ),
        );
        final existingId = 'c_existing_excel_auto';
        await db.into(db.customerInstallments).insert(
              CustomerInstallmentsCompanion.insert(
                id: existingId,
                branchId: 'b_default',
                saleId: 'SALE-EXIST-AUTO',
                customerId: (await db.select(db.customers).get()).first.id,
                totalPiasters: 303000,
                principalPiasters: 303000,
                interestBp: 0,
                monthlyAmountPiasters: 101000,
                remainingPiasters: 303000,
                durationMonths: 3,
                startDate: DateTime(2026, 9, 1),
                endDate: DateTime(2026, 12, 1),
                createdBy: 'admin',
                createdAt: DateTime(2026, 9, 1),
                updatedAt: DateTime(2026, 9, 1),
              ),
            );
        final payOnlyExcel = Excel.createExcel();
        payOnlyExcel.delete('Sheet1');
        final payOnlySheet =
            payOnlyExcel[ExcelWorkbookService.sheetInstallmentPayments];
        payOnlySheet.appendRow([
          TextCellValue('رقم العقد'),
          TextCellValue('اسم العميل'),
          TextCellValue('تاريخ الدفع'),
          TextCellValue('المبلغ (ج.م)'),
          TextCellValue('طريقة الدفع'),
          TextCellValue('رقم الإيصال'),
        ]);
        payOnlySheet.appendRow([
          TextCellValue('SALE-EXIST-AUTO'),
          TextCellValue('عميل قائم'),
          TextCellValue('2026-10-01'),
          DoubleCellValue(1000),
          TextCellValue('نقدي'),
          TextCellValue('REC-EXIST-1000'),
        ]);
        final pExistPay = await service.analyzeMultiSheetWorkbook(
          _encodeExcel(payOnlyExcel),
        );
        await service.executeWorkbookImport(
          preview: pExistPay,
          userId: 'admin',
        );
        final metaRowAfterExist = await (db.select(db.appMeta)
              ..where((t) => t.key.equals('installment_promissory_notes')))
            .getSingle();
        final metaMapAfterExist =
            jsonDecode(metaRowAfterExist.value) as Map<String, dynamic>;
        final existDeferrals =
            ((metaMapAfterExist[existingId] as Map)['deferrals'] as List)
                .whereType<Map>()
                .map(
                  (m) => InstallmentDeferralRecord.fromMap(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .toList();
        expect(existDeferrals.length, 1);
        final existRowDb = await (db.select(db.customerInstallments)
              ..where((t) => t.id.equals(existingId)))
            .getSingle();
        final existPaysDb = await (db.select(db.installmentPayments)
              ..where((t) => t.customerInstallmentId.equals(existingId)))
            .get();
        final existSched = InstallmentCalculator.buildScheduleWithReschedule(
          contract: CustomerInstallmentEntity(
            id: existRowDb.id,
            branchId: existRowDb.branchId,
            saleId: existRowDb.saleId,
            customerId: existRowDb.customerId,
            totalPiasters: existRowDb.totalPiasters,
            downPaymentPiasters: existRowDb.downPaymentPiasters,
            principalPiasters: existRowDb.principalPiasters,
            interestBp: existRowDb.interestBp,
            monthlyAmountPiasters: existRowDb.monthlyAmountPiasters,
            remainingPiasters: existRowDb.remainingPiasters,
            durationMonths: existRowDb.durationMonths,
            startDate: existRowDb.startDate,
            endDate: existRowDb.endDate,
            status: existRowDb.status,
            createdBy: existRowDb.createdBy,
            createdAt: existRowDb.createdAt,
            updatedAt: existRowDb.updatedAt,
            deferrals: existDeferrals,
          ),
          payments: existPaysDb
              .map(
                (p) => InstallmentPaymentEntity(
                  id: p.id,
                  branchId: p.branchId,
                  customerInstallmentId: p.customerInstallmentId,
                  amountPiasters: p.amountPiasters,
                  paymentMethod: p.paymentMethod,
                  paidAt: p.paidAt,
                  receiptNumber: p.receiptNumber,
                  notes: p.notes,
                  recordedBy: p.recordedBy,
                  createdAt: p.createdAt,
                  updatedAt: p.updatedAt,
                ),
              )
              .toList(),
        );
        expect(existSched.allocations[0].isPaid, isTrue);
        expect(existSched.schedule[0].amountPiasters, 100000);
        expect(existSched.schedule[2].amountPiasters, 102000);
      },
    );

    test(
      'Real-world flow: settings save (100 EGP threshold) -> Excel import with interest & OPENING_PAID -> InstallmentsFacadeImpl shows installment #1 isPaid (not متأخر جزئي)',
      () async {
        // 1) Save exact user settings via InstallmentAutomationSettingsService into AppMeta
        final autoService = InstallmentAutomationSettingsService(db);
        await autoService.save(
          const InstallmentAutomationSettings(
            excessBehavior: InstallmentExcessBehavior.next,
            underpaymentBehavior:
                InstallmentUnderpaymentBehavior.mergeSmallRemainder,
            underpaymentDestination: InstallmentUnderpaymentDestination.last,
            smallRemainderThresholdPiasters: 10000, // 100 EGP
          ),
        );

        // Setup InstallmentsFacadeImpl (same repository used by InstallmentDetailScreen)
        final auth = _FakeMonsterAuth();
        final gate = FeatureGate(db, auth, tx, bp);
        await db.into(db.users).insert(
              UsersCompanion.insert(
                id: 'admin',
                branchId: 'b_default',
                username: 'admin',
                displayName: 'مدير النظام',
                passwordHash: 'hash',
                passwordSalt: 'salt',
                role: 'admin',
                createdAt: DateTime(2026, 1, 1),
                updatedAt: DateTime(2026, 1, 1),
              ),
            );
        await gate.setFeatureEnabled(
          FeatureKeys.installments,
          true,
          userId: 'admin',
        );
        final pinService = ManagerPinService(db, tx, bp, auth, gate);
        final facade = InstallmentsFacadeImpl(db, tx, bp, auth, gate, pinService);

        // Build Excel with:
        // Contract A: principal 3,000 + 1% interest = 3,030 EGP (1,010 x 3), remaining 2,030 + payment 1,000 in دفعات_التقسيط
        // Contract B: principal 3,000 + totalAfterInterest 3,030 EGP (1,010 x 3), remaining 2,030 with NO row in دفعات_التقسيط (OPENING_PAID)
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
          TextCellValue('نسبة التقسيط (%)'),
          TextCellValue('الإجمالي بالتقسيط (ج.م)'),
          TextCellValue('عدد الأقساط'),
          TextCellValue('المتبقي الحالي (ج.م)'),
          TextCellValue('تاريخ البداية'),
        ]);
        instSheet.appendRow([
          TextCellValue('REAL-INT-PAY'),
          TextCellValue('01099112233'),
          TextCellValue('عميل فائدة ودفعة'),
          DoubleCellValue(3000),
          DoubleCellValue(0),
          DoubleCellValue(1),
          DoubleCellValue(3030),
          IntCellValue(3),
          DoubleCellValue(2030),
          TextCellValue('2026-09-01'),
        ]);
        instSheet.appendRow([
          TextCellValue('REAL-OPENING-ONLY'),
          TextCellValue('01099112244'),
          TextCellValue('عميل سداد افتتاحي فقط'),
          DoubleCellValue(3000),
          DoubleCellValue(0),
          DoubleCellValue(1),
          DoubleCellValue(3030),
          IntCellValue(3),
          DoubleCellValue(2030),
          TextCellValue('2026-09-01'),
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
          TextCellValue('REAL-INT-PAY'),
          TextCellValue('عميل فائدة ودفعة'),
          TextCellValue('2026-10-01'),
          DoubleCellValue(1000),
          TextCellValue('نقدي'),
          TextCellValue('REC-REAL-1000'),
        ]);

        final preview = await service.analyzeMultiSheetWorkbook(
          _encodeExcel(excel),
        );
        expect(
          preview.issues.where((i) => i.severity == ExcelIssueSeverity.error),
          isEmpty,
        );
        await service.executeWorkbookImport(preview: preview, userId: 'admin');

        // Read both contracts back via InstallmentsFacadeImpl (exact UI path)
        final contractsRes = await facade.listContracts();
        final contracts = contractsRes.getOrElse(() => const []);
        final contractA = contracts.firstWhere((c) => c.saleId.isNotEmpty && c.customerId != contracts.last.customerId);
        // Look up exact IDs from AppMeta migratedContractId
        final metaRow = await (db.select(db.appMeta)
              ..where((t) => t.key.equals('installment_promissory_notes')))
            .getSingle();
        final metaJson = jsonDecode(metaRow.value) as Map<String, dynamic>;
        final idA = metaJson.entries
            .firstWhere(
              (e) =>
                  e.value is Map &&
                  (e.value as Map)['migratedContractId'] == 'REAL-INT-PAY',
            )
            .key;
        final idB = metaJson.entries
            .firstWhere(
              (e) =>
                  e.value is Map &&
                  (e.value as Map)['migratedContractId'] == 'REAL-OPENING-ONLY',
            )
            .key;
        expect(contractA.id, anyOf(idA, idB));

        for (final id in [idA, idB]) {
          final gotContract =
              (await facade.getContract(id)).getOrElse(() => throw 'missing');
          final gotPayments =
              (await facade.listPayments(id)).getOrElse(() => const []);
          expect(gotContract.deferrals, hasLength(1));
          final built = InstallmentCalculator.buildScheduleWithReschedule(
            contract: gotContract,
            payments: gotPayments,
          );
          expect(built.allocations[0].isPaid, isTrue);
          expect(built.allocations[0].isPartiallyPaid, isFalse);
          expect(built.allocations[0].remainingPiasters, 0);
          expect(built.schedule[0].amountPiasters, 100000);
          expect(built.schedule[2].amountPiasters, 102000);
        }
      },
    );
  });
}
