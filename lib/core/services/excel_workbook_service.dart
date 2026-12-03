import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../features/customers/domain/entities/customer_entity.dart';
import '../../features/installments/data/services/installment_automation_settings_service.dart';
import '../../features/installments/domain/entities/customer_installment_entity.dart';
import '../../features/installments/domain/entities/installment_payment_entity.dart';
import '../../features/installments/domain/entities/installment_schedule_entry.dart';
import '../../features/installments/domain/services/installment_calculator.dart';
import '../../features/partners/domain/entities/partner_entity.dart';
import '../../features/products/domain/entities/activity_type.dart';
import '../../features/settings/data/services/activity_settings_service.dart';
import '../constants/retail_sector.dart';
import 'safe_excel_reader.dart';
import '../database/app_database.dart';
import '../database/branch_provider.dart';
import '../database/tx_writer.dart';
import '../di/injection.dart';
import 'excel_style_helper.dart';
import 'excel_workbook_models.dart';

/// Full Linked Excel Workbook Exporter + Shop Migration & Smart Column Mapper.
///
/// Designed to be completely standalone and testable with an in-memory [AppDatabase]
/// while leaving all legacy [ExcelService] methods untouched.
class ExcelWorkbookService {
  final AppDatabase _db;
  final BranchProvider _branchProvider;
  final TxWriter _txWriter;
  final ActivitySettingsService? _activitySettingsService;
  final _uuid = const Uuid();

  // Canonical Arabic sheet names used across Full Export & Migration Template
  static const sheetDashboard = 'الملخص_التنفيذي';
  static const sheetProducts = 'المنتجات_والمخزون';
  static const sheetCustomers = 'العملاء';
  static const sheetSuppliers = 'الموردين';
  static const sheetPartners = 'الشركاء';
  static const sheetSales = 'الفواتير';
  static const sheetSaleItems = 'تفاصيل_الفواتير';
  static const sheetInstallments = 'عقود_التقسيط';
  static const sheetInstallmentPayments = 'دفعات_التقسيط';
  static const sheetExpenses = 'المصروفات';
  static const sheetPurchases = 'المشتريات';
  static const sheetReturns = 'المرتجعات';
  static const sheetLowStock = 'نواقص_المخزون';
  static const sheetShifts = 'الورديات_والدرج';
  static const sheetWallets = 'المحافظ_الإلكترونية';
  static const sheetInventoryLogs = 'حركات_المخزن';
  static const sheetPartyPayments = 'تحصيلات_العملاء_والموردين';
  static const sheetCashMovements = 'حركات_الدرج';
  static const sheetStagnant = 'الأصناف_الراكدة';
  static const sheetInstructions = 'التعليمات';

  ExcelWorkbookService(
    this._db,
    this._branchProvider,
    this._txWriter, {
    ActivitySettingsService? activitySettingsService,
  }) : _activitySettingsService = activitySettingsService;

  Future<String> _resolveDefaultActivityType(String? override) async {
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    final svc =
        _activitySettingsService ??
        (getIt.isRegistered<ActivitySettingsService>()
            ? getIt<ActivitySettingsService>()
            : null);
    if (svc != null) {
      try {
        final enabled = await svc.getEnabledActivities();
        if (enabled.isNotEmpty && enabled.length < ActivityType.values.length) {
          return enabled.first.code;
        }
      } catch (_) {}
    }

    final metaRows = await _db.select(_db.appMeta).get();
    final enabledFromMeta = <String>[];
    String? sectorMode;
    for (final r in metaRows) {
      if (r.key.startsWith('activity.') && r.value == '1') {
        enabledFromMeta.add(r.key.replaceFirst('activity.', ''));
      } else if (r.key == RetailSector.metaKey) {
        sectorMode = r.value;
      }
    }
    if (enabledFromMeta.isNotEmpty &&
        enabledFromMeta.length < ActivityType.values.length) {
      return enabledFromMeta.first;
    }
    switch (sectorMode) {
      case RetailSector.houseware:
        return ActivityType.homeLiving.code;
      case RetailSector.supermarket:
        return ActivityType.supermarketGroceries.code;
      case RetailSector.hospitality:
        return ActivityType.restaurantsCafes.code;
      default:
        return ActivityType.clothing.code;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. FIELD SPECIFICATIONS FOR SMART COLUMN MAPPER
  // ═══════════════════════════════════════════════════════════════════════════

  /// Converts low-level file, ZIP, Excel, and SQLite errors into clear,
  /// actionable Arabic messages for end users.
  static String friendlyErrorMessage(Object error, String fallback) {
    if (error is ExcelUserException) {
      return error.message;
    }
    if (error is FileSystemException) {
      final msg = error.osError?.message.toLowerCase() ?? '';
      final errCode = error.osError?.errorCode;
      if (errCode == 32 ||
          msg.contains('being used by another process') ||
          msg.contains('access')) {
        return 'الملف مفتوح حالياً في برنامج آخر (مثل Excel أو WPS)؛ يرجى إغلاقه أولاً أو حفظه باسم مختلف.';
      }
      return 'تعذر الوصول إلى الملف على الجهاز؛ تأكد من صلاحية المجلد وحاول مرة أخرى.';
    }
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('password') ||
        lower.contains('encrypt') ||
        lower.contains('zip') ||
        lower.contains('archive')) {
      return SafeExcelReader.unsupportedOrEncryptedMessage;
    }
    if (lower.contains('sqlite') || lower.contains('unique constraint')) {
      return 'تعارض في البيانات أثناء الحفظ (يوجد سجل مكرر بنفس المعرف أو الكود)؛ تم التراجع بأمان دون تعديل قاعدة البيانات.';
    }
    if (lower.contains('exception') ||
        lower.contains('null check') ||
        lower.contains('rangeerror') ||
        lower.contains('stateerror')) {
      return fallback;
    }
    return raw.isEmpty ? fallback : raw;
  }

  static List<ExcelFieldSpec> fieldSpecsFor(ExcelImportEntity entity) {
    switch (entity) {
      case ExcelImportEntity.products:
        return const [
          ExcelFieldSpec(
            key: 'productName',
            arabicLabel: 'اسم المنتج',
            required: true,
            hint: 'مثال: تيشيرت قطن بولو',
          ),
          ExcelFieldSpec(
            key: 'categoryName',
            arabicLabel: 'التصنيف / القسم',
            hint: 'مثال: تيشيرتات (الافتراضي: عام)',
          ),
          ExcelFieldSpec(
            key: 'sku',
            arabicLabel: 'الكود / الباركود (SKU)',
            hint: 'يُولَّد تلقائياً إن تُرك فارغاً',
          ),
          ExcelFieldSpec(
            key: 'size',
            arabicLabel: 'المقاس',
            hint: 'الافتراضي: قياسي',
          ),
          ExcelFieldSpec(
            key: 'color',
            arabicLabel: 'اللون',
            hint: 'الافتراضي: افتراضي',
          ),
          ExcelFieldSpec(key: 'costPrice', arabicLabel: 'سعر التكلفة (ج.م)'),
          ExcelFieldSpec(
            key: 'sellPrice',
            arabicLabel: 'سعر البيع القطاعي (ج.م)',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'wholesalePrice',
            arabicLabel: 'سعر الجملة (ج.م)',
          ),
          ExcelFieldSpec(
            key: 'quantity',
            arabicLabel: 'الكمية / الرصيد الحالي',
          ),
          ExcelFieldSpec(key: 'minStock', arabicLabel: 'حد الطلب للتنبيه'),
        ];
      case ExcelImportEntity.customers:
        return const [
          ExcelFieldSpec(
            key: 'name',
            arabicLabel: 'اسم العميل',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'phone',
            arabicLabel: 'رقم الهاتف',
            required: false,
            hint: 'مفتاح الربط الفريد للعميل (اختياري)',
          ),
          ExcelFieldSpec(
            key: 'customerType',
            arabicLabel: 'نوع العميل (قطاعي / جملة)',
          ),
          ExcelFieldSpec(key: 'discountPercent', arabicLabel: 'نسبة الخصم (%)'),
          ExcelFieldSpec(key: 'loyaltyPoints', arabicLabel: 'نقاط الولاء'),
        ];
      case ExcelImportEntity.suppliers:
        return const [
          ExcelFieldSpec(
            key: 'name',
            arabicLabel: 'اسم المورد',
            required: true,
          ),
          ExcelFieldSpec(key: 'phone', arabicLabel: 'رقم الهاتف'),
          ExcelFieldSpec(
            key: 'companyName',
            arabicLabel: 'اسم الشركة / المصنع',
          ),
          ExcelFieldSpec(key: 'address', arabicLabel: 'العنوان'),
          ExcelFieldSpec(
            key: 'balance',
            arabicLabel: 'الرصيد المستحق للمورد (ج.م)',
          ),
        ];
      case ExcelImportEntity.installments:
        return const [
          ExcelFieldSpec(
            key: 'contractId',
            arabicLabel: 'رقم العقد',
          ),
          ExcelFieldSpec(
            key: 'customerPhone',
            arabicLabel: 'هاتف العميل',
            required: false,
            hint: 'اختياري إذا تم إدخال اسم العميل',
          ),
          ExcelFieldSpec(
            key: 'customerName',
            arabicLabel: 'اسم العميل',
            hint: 'يُستخدم لإنشاء العميل تلقائياً إن لم يكن مسجلاً',
          ),
          ExcelFieldSpec(
            key: 'total',
            arabicLabel: 'أصل المبلغ قبل التقسيط / الكاش (ج.م)',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'downPayment',
            arabicLabel: 'المقدم المدفوع (ج.م)',
          ),
          ExcelFieldSpec(
            key: 'interestPercent',
            arabicLabel: 'نسبة التقسيط (%)',
          ),
          ExcelFieldSpec(
            key: 'durationMonths',
            arabicLabel: 'عدد الأقساط',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'intervalDays',
            arabicLabel: 'دورية السداد (أيام)',
            hint: '0 = شهري، 7 = أسبوعي، 15 = نصف شهري',
          ),
          ExcelFieldSpec(
            key: 'remaining',
            arabicLabel: 'المتبقي الحالي (ج.م)',
            required: false,
            hint: 'مطلوب أو يُحسب تلقائياً من عمود إجمالي المدفوع',
          ),
          ExcelFieldSpec(
            key: 'paidAmount',
            arabicLabel: 'إجمالي المدفوع (ج.م)',
            hint: 'بديل اختياري لحساب المتبقي تلقائياً (الإجمالي - المدفوع)',
          ),
          ExcelFieldSpec(
            key: 'startDate',
            arabicLabel: 'تاريخ بداية العقد (YYYY-MM-DD)',
          ),
          ExcelFieldSpec(
            key: 'status',
            arabicLabel: 'حالة العقد (نشط / متأخر / مكتمل)',
          ),
          ExcelFieldSpec(
            key: 'secondaryPhone',
            arabicLabel: 'هاتف إضافي للعميل',
          ),
          ExcelFieldSpec(
            key: 'guarantorName',
            arabicLabel: 'اسم الضامن',
          ),
          ExcelFieldSpec(
            key: 'guarantorPhone',
            arabicLabel: 'هاتف الضامن',
          ),
          ExcelFieldSpec(
            key: 'productDescription',
            arabicLabel: 'اسم المنتج / البيان',
          ),
          ExcelFieldSpec(
            key: 'notes',
            arabicLabel: 'ملاحظات',
          ),
          ExcelFieldSpec(
            key: 'totalAfterInterest',
            arabicLabel: 'الإجمالي بالتقسيط (ج.م - اختياري يغني عن النسبة)',
          ),
          ExcelFieldSpec(
            key: 'firstDueDate',
            arabicLabel: 'تاريخ أول قسط (اختياري)',
          ),
          ExcelFieldSpec(
            key: 'waivedAmount',
            arabicLabel: 'خصم / سماح (ج.م - اختياري)',
          ),
        ];
      case ExcelImportEntity.installmentPayments:
        return const [
          ExcelFieldSpec(
            key: 'contractId',
            arabicLabel: 'رقم العقد',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'customerName',
            arabicLabel: 'اسم العميل',
          ),
          ExcelFieldSpec(
            key: 'paidAt',
            arabicLabel: 'تاريخ الدفع',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'amount',
            arabicLabel: 'المبلغ (ج.م)',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'paymentMethod',
            arabicLabel: 'طريقة الدفع',
          ),
          ExcelFieldSpec(
            key: 'receiptNumber',
            arabicLabel: 'رقم الإيصال',
          ),
          ExcelFieldSpec(
            key: 'notes',
            arabicLabel: 'ملاحظات',
          ),
          ExcelFieldSpec(
            key: 'excessDestination',
            arabicLabel: 'توجيه الزيادة (اختياري)',
            hint: 'اتركه فارغاً لآخر قسط، أو اكتب: التالي',
          ),
        ];
      case ExcelImportEntity.expenses:
        return const [
          ExcelFieldSpec(
            key: 'category',
            arabicLabel: 'بند المصروف',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'amount',
            arabicLabel: 'المبلغ (ج.م)',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'expenseDate',
            arabicLabel: 'تاريخ المصروف (YYYY-MM-DD)',
          ),
          ExcelFieldSpec(key: 'notes', arabicLabel: 'ملاحظات'),
        ];
      case ExcelImportEntity.historicalSales:
        return const [
          ExcelFieldSpec(
            key: 'shortRef',
            arabicLabel: 'رقم الفاتورة (اختياري)',
          ),
          ExcelFieldSpec(
            key: 'total',
            arabicLabel: 'إجمالي الفاتورة (ج.م)',
            required: true,
          ),
          ExcelFieldSpec(
            key: 'paymentMethod',
            arabicLabel: 'طريقة الدفع (cash / card)',
          ),
          ExcelFieldSpec(
            key: 'date',
            arabicLabel: 'تاريخ الفاتورة (YYYY-MM-DD)',
          ),
          ExcelFieldSpec(
            key: 'customerName',
            arabicLabel: 'اسم العميل (اختياري)',
          ),
        ];
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. FULL LINKED WORKBOOK EXPORT (12 RELATIONAL SHEETS WITH LIVE FORMULAS)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Builds the complete multi-sheet Excel workbook bytes with live formulas.
  Future<({Uint8List bytes, ExcelFullExportResult meta})>
  buildFullWorkbookBytes() async {
    final products = await (_db.select(
      _db.products,
    )..where((p) => p.deletedAt.isNull())).get();
    final variants = await (_db.select(
      _db.productVariants,
    )..where((v) => v.deletedAt.isNull())).get();
    final categories = await (_db.select(
      _db.categories,
    )..where((c) => c.deletedAt.isNull())).get();
    final customers = await (_db.select(
      _db.customers,
    )..where((c) => c.deletedAt.isNull())).get();
    final suppliers = await (_db.select(
      _db.suppliers,
    )..where((s) => s.deletedAt.isNull())).get();
    final users = await (_db.select(
      _db.users,
    )..where((u) => u.deletedAt.isNull())).get();
    final sales =
        await (_db.select(_db.sales)
              ..where((s) => s.deletedAt.isNull())
              ..orderBy([(s) => drift.OrderingTerm.desc(s.date)]))
            .get();
    final saleItems = await _db.select(_db.saleItems).get();
    final installments =
        await (_db.select(_db.customerInstallments)
              ..where((c) => c.deletedAt.isNull())
              ..orderBy([(c) => drift.OrderingTerm.desc(c.startDate)]))
            .get();
    final installmentPayments =
        await (_db.select(_db.installmentPayments)
              ..where((p) => p.deletedAt.isNull())
              ..orderBy([(p) => drift.OrderingTerm.desc(p.paidAt)]))
            .get();
    final expenses =
        await (_db.select(_db.expenses)
              ..where((e) => e.deletedAt.isNull())
              ..orderBy([(e) => drift.OrderingTerm.desc(e.expenseDate)]))
            .get();
    final purchases =
        await (_db.select(_db.purchases)
              ..where((p) => p.deletedAt.isNull())
              ..orderBy([(p) => drift.OrderingTerm.desc(p.purchaseDate)]))
            .get();
    final returns =
        await (_db.select(_db.returns)
              ..where((r) => r.deletedAt.isNull())
              ..orderBy([(r) => drift.OrderingTerm.desc(r.date)]))
            .get();
    final shifts =
        await (_db.select(_db.shifts)
              ..where((s) => s.deletedAt.isNull())
              ..orderBy([(s) => drift.OrderingTerm.desc(s.openedAt)]))
            .get();
    final wallets = await (_db.select(
      _db.cashWallets,
    )..where((w) => w.deletedAt.isNull())).get();
    final inventoryLogs =
        await (_db.select(_db.inventoryLogs)
              ..orderBy([(l) => drift.OrderingTerm.desc(l.createdAt)])
              ..limit(2000))
            .get();
    final customerPayments =
        await (_db.select(_db.customerPayments)
              ..where((p) => p.deletedAt.isNull())
              ..orderBy([(p) => drift.OrderingTerm.desc(p.paymentDate)]))
            .get();
    final supplierPayments =
        await (_db.select(_db.supplierPayments)
              ..orderBy([(p) => drift.OrderingTerm.desc(p.paymentDate)]))
            .get();
    final cashMovements =
        await (_db.select(_db.cashMovements)
              ..where((m) => m.deletedAt.isNull())
              ..orderBy([(m) => drift.OrderingTerm.desc(m.createdAt)])
              ..limit(2000))
            .get();
    final partners = await _loadPartners();
    final instMetaMap = await _loadInstallmentNotesMeta();

    final catMap = {for (final c in categories) c.id: c.name};
    final prodMap = {for (final p in products) p.id: p};
    final variantMap = {for (final v in variants) v.id: v};
    final custMap = {for (final c in customers) c.id: c};
    final supMap = {for (final s in suppliers) s.id: s};
    final userMap = {for (final u in users) u.id: u.displayName};
    final saleMap = {for (final s in sales) s.id: s};
    final instMap = {for (final i in installments) i.id: i};

    // Only keep sale items belonging to non-deleted sales
    final validSaleItems = saleItems
        .where((i) => saleMap.containsKey(i.saleId))
        .toList();

    final excel = Excel.createExcel();
    final headerStyle = _headerStyle();
    final accentHeaderStyle = _accentHeaderStyle();
    final highlightStyle = _highlightRowStyle();

    // Create all sheets in clean logical order
    final dashSheet = excel[sheetDashboard];
    final prodSheet = excel[sheetProducts];
    final custSheet = excel[sheetCustomers];
    final supSheet = excel[sheetSuppliers];
    final partnerSheet = excel[sheetPartners];
    final salesSheet = excel[sheetSales];
    final itemsSheet = excel[sheetSaleItems];
    final instSheet = excel[sheetInstallments];
    final paySheet = excel[sheetInstallmentPayments];
    final expSheet = excel[sheetExpenses];
    final purSheet = excel[sheetPurchases];
    final retSheet = excel[sheetReturns];
    final lowStockSheet = excel[sheetLowStock];
    final shiftsSheet = excel[sheetShifts];
    final walletsSheet = excel[sheetWallets];
    final invLogsSheet = excel[sheetInventoryLogs];
    final partyPaySheet = excel[sheetPartyPayments];
    final cashMovSheet = excel[sheetCashMovements];
    final stagnantSheet = excel[sheetStagnant];

    excel.setDefaultSheet(sheetDashboard);
    if (excel.tables.containsKey('Sheet1')) {
      excel.delete('Sheet1');
    }

    // Row end indices (header = row 1, data starts at row 2)
    final pEnd = variants.length + 1;
    final cEnd = customers.length + 1;
    final supEnd = suppliers.length + 1;
    final sEnd = sales.length + 1;
    final siEnd = validSaleItems.length + 1;
    final insEnd = installments.length + 1;
    final payEnd = installmentPayments.length + 1;
    final expEnd = expenses.length + 1;
    final purEnd = purchases.length + 1;
    final retEnd = returns.length + 1;

    // ─── Sheet 1: الملخص_التنفيذي (Live Linked Dashboard) ───────────────────
    _appendStyledHeader(dashSheet, const [
      'المؤشر المالي / التشغيلي',
      'القيمة (مربوطة بالمعادلات)',
      'الوحدة / البيان',
    ], accentHeaderStyle);

    final dashRows = <(String, CellValue, String)>[
      (
        'إجمالي المبيعات (الفواتير المكتملة)',
        sales.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetSales'!J2:J$sEnd,\"مكتملة\",'$sheetSales'!H2:H$sEnd)",
              ),
        'ج.م — مربوط بشيت الفواتير',
      ),
      (
        'إجمالي تكلفة البضاعة المباعة (COGS)',
        validSaleItems.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetSaleItems'!L2:L$siEnd)"),
        'ج.م — مربوط بشيت تفاصيل الفواتير',
      ),
      (
        'مجمل ربح المبيعات',
        FormulaCellValue('B2-B3'),
        'ج.م — المبيعات ناقص التكلفة',
      ),
      (
        'إجمالي المصروفات التشغيلية',
        expenses.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetExpenses'!C2:C$expEnd,\"مصروف تشغيلي\",'$sheetExpenses'!D2:D$expEnd)",
              ),
        'ج.م — مربوط بشيت المصروفات',
      ),
      (
        'صافي الربح التشغيلي',
        FormulaCellValue('B4-B5'),
        'ج.م — مجمل الربح ناقص المصروفات',
      ),
      (
        'قيمة المخزون الحالي (بالتكلفة)',
        variants.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetProducts'!K2:K$pEnd)"),
        'ج.م — مربوط بشيت المنتجات والمخزون',
      ),
      (
        'قيمة المخزون الحالي (بسعر البيع)',
        variants.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetProducts'!L2:L$pEnd)"),
        'ج.م — مربوط بشيت المنتجات والمخزون',
      ),
      (
        'إجمالي رصيد التقسيط المتبقي على العملاء',
        installments.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetInstallments'!O2:O$insEnd,\"نشط\",'$sheetInstallments'!L2:L$insEnd)+SUMIF('$sheetInstallments'!O2:O$insEnd,\"متأخر\",'$sheetInstallments'!L2:L$insEnd)",
              ),
        'ج.م — مربوط بشيت عقود التقسيط',
      ),
      (
        'إجمالي أرصدة الموردين المستحقة',
        suppliers.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetSuppliers'!E2:E$supEnd)"),
        'ج.م — مربوط بشيت الموردين',
      ),
      (
        'إجمالي المرتجعات',
        returns.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetReturns'!E2:E$retEnd)"),
        'ج.م — مربوط بشيت المرتجعات',
      ),
      (
        'إجمالي فواتير المشتريات',
        purchases.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue("SUM('$sheetPurchases'!E2:E$purEnd)"),
        'ج.م — مربوط بشيت المشتريات',
      ),
      (
        'عدد الأصناف المسجلة (SKUs)',
        variants.isEmpty
            ? IntCellValue(0)
            : FormulaCellValue("COUNTA('$sheetProducts'!C2:C$pEnd)"),
        'صنف',
      ),
      (
        'عدد العملاء المسجلين',
        customers.isEmpty
            ? IntCellValue(0)
            : FormulaCellValue("COUNTA('$sheetCustomers'!A2:A$cEnd)"),
        'عميل',
      ),
      (
        'إجمالي عدد الفواتير',
        sales.isEmpty
            ? IntCellValue(0)
            : FormulaCellValue("COUNTA('$sheetSales'!A2:A$sEnd)"),
        'فاتورة',
      ),
    ];

    for (var i = 0; i < dashRows.length; i++) {
      final r = dashRows[i];
      dashSheet.appendRow([TextCellValue(r.$1), r.$2, TextCellValue(r.$3)]);
    }
    ExcelStyleHelper.styleDataRows(
      dashSheet,
      startRow: 1,
      rowCount: dashRows.length,
      colCount: 3,
      currencyCols: {1},
    );
    for (var i = 0; i < dashRows.length; i++) {
      // Highlight key profit rows (row index 3 = Gross Profit, 5 = Net Profit)
      if (i == 2 || i == 4) {
        _styleRow(dashSheet, i + 1, 3, highlightStyle);
      }
    }
    _setColumnWidths(dashSheet, const [38, 24, 34]);

    // ─── Sheet 2: المنتجات_والمخزون ──────────────────────────────────────────
    _appendStyledHeader(prodSheet, const [
      'اسم المنتج',
      'التصنيف',
      'كود الصنف (SKU)',
      'المقاس',
      'اللون',
      'سعر التكلفة (ج.م)',
      'سعر البيع (ج.م)',
      'سعر الجملة (ج.م)',
      'الكمية',
      'حد الطلب',
      'قيمة المخزون بالتكلفة (ج.م)',
      'قيمة المخزون بالبيع (ج.م)',
    ], headerStyle);
    for (var i = 0; i < variants.length; i++) {
      final v = variants[i];
      final prod = prodMap[v.productId];
      final rowNum = i + 2;
      prodSheet.appendRow([
        TextCellValue(prod?.name ?? v.productId),
        TextCellValue(
          prod != null ? (catMap[prod.categoryId] ?? 'عام') : 'عام',
        ),
        TextCellValue(v.sku),
        TextCellValue(v.size),
        TextCellValue(v.color),
        DoubleCellValue(v.costPrice / 100.0),
        DoubleCellValue(v.sellPrice / 100.0),
        DoubleCellValue(v.wholesalePrice / 100.0),
        IntCellValue(v.quantity),
        IntCellValue(prod?.minStock ?? 5),
        FormulaCellValue('F$rowNum*I$rowNum'),
        FormulaCellValue('G$rowNum*I$rowNum'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      prodSheet,
      startRow: 1,
      rowCount: variants.length,
      colCount: 12,
      currencyCols: {5, 6, 7, 10, 11},
      centerCols: {2, 3, 4, 8, 9},
    );
    for (var i = 0; i < variants.length; i++) {
      final v = variants[i];
      final minS = prodMap[v.productId]?.minStock ?? 5;
      if (v.quantity <= 0) {
        _styleRow(
          prodSheet,
          i + 1,
          12,
          ExcelStyleHelper.dangerRowStyle(isCurrency: false),
        );
      } else if (v.quantity <= minS) {
        _styleRow(
          prodSheet,
          i + 1,
          12,
          ExcelStyleHelper.warningRowStyle(isCurrency: false),
        );
      }
    }
    if (variants.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        prodSheet,
        rowIndex: variants.length + 1,
        cells: [
          TextCellValue('الإجمالي (${variants.length} صنف)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(I2:I$pEnd)'),
          TextCellValue(''),
          FormulaCellValue('SUM(K2:K$pEnd)'),
          FormulaCellValue('SUM(L2:L$pEnd)'),
        ],
        currencyCols: {10, 11},
      );
    }
    _setColumnWidths(prodSheet, const [
      26,
      18,
      20,
      12,
      14,
      16,
      16,
      16,
      12,
      12,
      22,
      22,
    ]);

    // ─── Sheet 3: العملاء (Linked to Sales & Installments) ──────────────────
    _appendStyledHeader(custSheet, const [
      'هاتف العميل',
      'اسم العميل',
      'النوع',
      'نسبة الخصم (%)',
      'نقاط الولاء',
      'عدد الفواتير',
      'إجمالي المشتريات (ج.م)',
      'متبقي التقسيط (ج.م)',
    ], headerStyle);
    for (var i = 0; i < customers.length; i++) {
      final c = customers[i];
      final rowNum = i + 2;
      custSheet.appendRow([
        TextCellValue(
          CustomerEntity.isRealPhoneValue(c.phone) ? c.phone : '',
        ),
        TextCellValue(c.name),
        TextCellValue(c.customerType == 'wholesale' ? 'جملة' : 'قطاعي'),
        IntCellValue(c.discountPercent),
        IntCellValue(c.loyaltyPoints),
        sales.isEmpty
            ? IntCellValue(0)
            : FormulaCellValue("COUNTIF('$sheetSales'!D2:D$sEnd,A$rowNum)"),
        sales.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetSales'!D2:D$sEnd,A$rowNum,'$sheetSales'!H2:H$sEnd)",
              ),
        installments.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetInstallments'!D2:D$insEnd,A$rowNum,'$sheetInstallments'!L2:L$insEnd)",
              ),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      custSheet,
      startRow: 1,
      rowCount: customers.length,
      colCount: 8,
      currencyCols: {6, 7},
      centerCols: {0, 2, 3, 4, 5},
    );
    if (customers.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        custSheet,
        rowIndex: customers.length + 1,
        cells: [
          TextCellValue('الإجمالي (${customers.length} عميل)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$cEnd)'),
          FormulaCellValue('SUM(F2:F$cEnd)'),
          FormulaCellValue('SUM(G2:G$cEnd)'),
          FormulaCellValue('SUM(H2:H$cEnd)'),
        ],
        currencyCols: {6, 7},
      );
    }
    _setColumnWidths(custSheet, const [18, 24, 12, 15, 14, 14, 20, 20]);

    // ─── Sheet 4: الموردين (Linked to Purchases) ────────────────────────────
    _appendStyledHeader(supSheet, const [
      'اسم المورد',
      'الهاتف',
      'الشركة',
      'العنوان',
      'الرصيد المستحق (ج.م)',
      'عدد فواتير الشراء',
      'إجمالي المشتريات (ج.م)',
    ], headerStyle);
    for (var i = 0; i < suppliers.length; i++) {
      final s = suppliers[i];
      final rowNum = i + 2;
      supSheet.appendRow([
        TextCellValue(s.name),
        TextCellValue(s.phone ?? ''),
        TextCellValue(s.companyName ?? ''),
        TextCellValue(s.address ?? ''),
        DoubleCellValue(s.balance / 100.0),
        purchases.isEmpty
            ? IntCellValue(0)
            : FormulaCellValue(
                "COUNTIF('$sheetPurchases'!C2:C$purEnd,A$rowNum)",
              ),
        purchases.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetPurchases'!C2:C$purEnd,A$rowNum,'$sheetPurchases'!E2:E$purEnd)",
              ),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      supSheet,
      startRow: 1,
      rowCount: suppliers.length,
      colCount: 7,
      currencyCols: {4, 6},
      centerCols: {1, 5},
    );
    if (suppliers.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        supSheet,
        rowIndex: suppliers.length + 1,
        cells: [
          TextCellValue('الإجمالي (${suppliers.length} مورد)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$supEnd)'),
          FormulaCellValue('SUM(F2:F$supEnd)'),
          FormulaCellValue('SUM(G2:G$supEnd)'),
        ],
        currencyCols: {4, 6},
      );
    }
    _setColumnWidths(supSheet, const [24, 18, 22, 26, 20, 16, 20]);

    // ─── Sheet 5: الشركاء (Live Linked to Dashboard Net Profit) ──────────────
    _appendStyledHeader(partnerSheet, const [
      'اسم الشريك',
      'الهاتف',
      'نسبة الشراكة (%)',
      'رأس المال المساهم (ج.م)',
      'المسحوبات من الأرباح (ج.م)',
      'نصيب الربح التقديري (ج.م)',
    ], headerStyle);
    for (var i = 0; i < partners.length; i++) {
      final p = partners[i];
      final rowNum = i + 2;
      partnerSheet.appendRow([
        TextCellValue(p.name),
        TextCellValue(p.phone ?? ''),
        DoubleCellValue(p.percentage),
        DoubleCellValue(p.capital / 100.0),
        DoubleCellValue(p.totalProfitWithdrawn / 100.0),
        FormulaCellValue("'$sheetDashboard'!B6*(C$rowNum/100)"),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      partnerSheet,
      startRow: 1,
      rowCount: partners.length,
      colCount: 6,
      currencyCols: {3, 4, 5},
      centerCols: {1, 2},
    );
    if (partners.isNotEmpty) {
      final partEnd = partners.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        partnerSheet,
        rowIndex: partners.length + 1,
        cells: [
          TextCellValue('الإجمالي (${partners.length} شريك)'),
          TextCellValue(''),
          FormulaCellValue('SUM(C2:C$partEnd)'),
          FormulaCellValue('SUM(D2:D$partEnd)'),
          FormulaCellValue('SUM(E2:E$partEnd)'),
          FormulaCellValue('SUM(F2:F$partEnd)'),
        ],
        currencyCols: {3, 4, 5},
      );
    }
    _setColumnWidths(partnerSheet, const [24, 18, 16, 22, 22, 24]);

    // ─── Sheet 6: الفواتير ──────────────────────────────────────────────────
    _appendStyledHeader(salesSheet, const [
      'رقم الفاتورة',
      'التاريخ والوقت',
      'اسم العميل',
      'هاتف العميل',
      'الكاشير',
      'المبلغ قبل الخصم (ج.م)',
      'الخصم (ج.م)',
      'الصافي النهائي (ج.م)',
      'طريقة الدفع',
      'الحالة',
      'ملاحظات',
    ], headerStyle);
    for (final s in sales) {
      final cust = s.customerId != null ? custMap[s.customerId] : null;
      salesSheet.appendRow([
        TextCellValue(s.shortRef),
        TextCellValue(_formatDateTime(s.date)),
        TextCellValue(cust?.name ?? 'عميل نقدي'),
        TextCellValue(cust?.phone ?? ''),
        TextCellValue(userMap[s.cashierId] ?? s.cashierId),
        DoubleCellValue(s.subtotal / 100.0),
        DoubleCellValue(s.discountAmount / 100.0),
        DoubleCellValue(s.total / 100.0),
        TextCellValue(_formatPaymentMethod(s.paymentMethod)),
        TextCellValue(s.status == 'cancelled' ? 'ملغاة' : 'مكتملة'),
        TextCellValue(s.note ?? ''),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      salesSheet,
      startRow: 1,
      rowCount: sales.length,
      colCount: 11,
      currencyCols: {5, 6, 7},
      centerCols: {0, 1, 3, 8, 9},
    );
    for (var i = 0; i < sales.length; i++) {
      if (sales[i].status == 'cancelled') {
        _styleRow(
          salesSheet,
          i + 1,
          11,
          ExcelStyleHelper.dangerRowStyle(isCurrency: false),
        );
      }
    }
    if (sales.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        salesSheet,
        rowIndex: sales.length + 1,
        cells: [
          TextCellValue('الإجمالي (${sales.length} فاتورة)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(F2:F$sEnd)'),
          FormulaCellValue('SUM(G2:G$sEnd)'),
          FormulaCellValue('SUM(H2:H$sEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {5, 6, 7},
      );
    }
    _setColumnWidths(salesSheet, const [
      18,
      20,
      22,
      16,
      18,
      18,
      14,
      18,
      16,
      12,
      24,
    ]);

    // ─── Sheet 7: تفاصيل_الفواتير (Linked to Sales & Products) ───────────────
    _appendStyledHeader(itemsSheet, const [
      'رقم الفاتورة',
      'التاريخ',
      'كود الصنف (SKU)',
      'اسم المنتج',
      'اللون',
      'المقاس',
      'الكمية',
      'سعر بيع الوحدة (ج.م)',
      'تكلفة الوحدة (ج.م)',
      'خصم السطر (ج.م)',
      'صافي السطر (ج.م)',
      'إجمالي التكلفة (ج.م)',
      'ربح السطر (ج.م)',
    ], headerStyle);
    for (var i = 0; i < validSaleItems.length; i++) {
      final item = validSaleItems[i];
      final sale = saleMap[item.saleId];
      final variant = variantMap[item.variantId];
      final rowNum = i + 2;
      itemsSheet.appendRow([
        TextCellValue(sale?.shortRef ?? item.saleId),
        TextCellValue(sale != null ? _formatDateTime(sale.date) : ''),
        TextCellValue(variant?.sku ?? item.variantId),
        TextCellValue(item.productName),
        TextCellValue(item.color),
        TextCellValue(item.size),
        IntCellValue(item.qty),
        DoubleCellValue(item.priceSnapshot / 100.0),
        DoubleCellValue(item.costSnapshot / 100.0),
        DoubleCellValue(
          (item.lineDiscount + item.promotionDiscountPiasters) / 100.0,
        ),
        DoubleCellValue(item.lineTotal / 100.0),
        FormulaCellValue('G$rowNum*I$rowNum'),
        FormulaCellValue('K$rowNum-L$rowNum'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      itemsSheet,
      startRow: 1,
      rowCount: validSaleItems.length,
      colCount: 13,
      currencyCols: {7, 8, 9, 10, 11, 12},
      centerCols: {0, 1, 2, 4, 5, 6},
    );
    if (validSaleItems.isNotEmpty) {
      final itEnd = validSaleItems.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        itemsSheet,
        rowIndex: validSaleItems.length + 1,
        cells: [
          TextCellValue('الإجمالي (${validSaleItems.length} سطر)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(G2:G$itEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(J2:J$itEnd)'),
          FormulaCellValue('SUM(K2:K$itEnd)'),
          FormulaCellValue('SUM(L2:L$itEnd)'),
          FormulaCellValue('SUM(M2:M$itEnd)'),
        ],
        currencyCols: {9, 10, 11, 12},
      );
    }
    _setColumnWidths(itemsSheet, const [
      18,
      20,
      18,
      24,
      12,
      12,
      10,
      18,
      16,
      14,
      16,
      18,
      16,
    ]);

    // ─── Sheet 8: عقود_التقسيط (Linked to Installment Payments) ─────────────
    _appendStyledHeader(instSheet, const [
      'رقم العقد',
      'رقم الفاتورة',
      'اسم العميل',
      'هاتف العميل',
      'إجمالي الفاتورة (ج.م)',
      'المقدم (ج.م)',
      'المبلغ الممول (ج.م)',
      'نسبة التقسيط (%)',
      'عدد الأقساط',
      'قيمة القسط (ج.م)',
      'إجمالي المسدد (ج.م)',
      'المتبقي الحالي (ج.م)',
      'تاريخ البداية',
      'تاريخ النهاية',
      'الحالة',
      'دورية السداد (أيام)',
      'هاتف إضافي للعميل',
      'اسم الضامن',
      'هاتف الضامن',
      'تاريخ أول قسط',
      'خصم السماح / الإعفاء (ج.م)',
    ], headerStyle);
    final waiverByContractId = <String, int>{};
    for (final p in installmentPayments) {
      if (p.receiptNumber == 'INTEREST_WAIVER' || p.paymentMethod == 'waiver') {
        waiverByContractId[p.customerInstallmentId] =
            (waiverByContractId[p.customerInstallmentId] ?? 0) +
                p.amountPiasters;
      }
    }
    for (var i = 0; i < installments.length; i++) {
      final c = installments[i];
      final cust = custMap[c.customerId];
      final sale = saleMap[c.saleId];
      final meta = instMetaMap[c.id];
      final intervalDays = (meta?['intervalDays'] as num?)?.toInt() ?? 0;
      final secondaryPhone = (meta?['secondaryPhone'] as String?) ?? '';
      final guarantorName = (meta?['guarantorName'] as String?) ?? '';
      final guarantorPhone = (meta?['guarantorPhone'] as String?) ?? '';
      final rawFirstDue = meta?['firstDueDate'];
      final parsedFirstDue = rawFirstDue is String && rawFirstDue.isNotEmpty
          ? DateTime.tryParse(rawFirstDue)
          : null;
      final firstDueFormatted =
          parsedFirstDue != null ? _formatDate(parsedFirstDue) : '';
      final waivedEgp = (waiverByContractId[c.id] ?? 0) / 100.0;
      final rowNum = i + 2;
      instSheet.appendRow([
        TextCellValue(c.id),
        TextCellValue(sale?.shortRef ?? c.saleId),
        TextCellValue(cust?.name ?? c.customerId),
        TextCellValue(
          cust != null && CustomerEntity.isRealPhoneValue(cust.phone)
              ? cust.phone
              : '',
        ),
        DoubleCellValue(c.totalPiasters / 100.0),
        DoubleCellValue(c.downPaymentPiasters / 100.0),
        FormulaCellValue('E$rowNum-F$rowNum'),
        DoubleCellValue(c.interestBp / 100.0),
        IntCellValue(c.durationMonths),
        DoubleCellValue(c.monthlyAmountPiasters / 100.0),
        installmentPayments.isEmpty
            ? DoubleCellValue(0.0)
            : FormulaCellValue(
                "SUMIF('$sheetInstallmentPayments'!A2:A$payEnd,A$rowNum,'$sheetInstallmentPayments'!D2:D$payEnd)",
              ),
        DoubleCellValue(c.remainingPiasters / 100.0),
        TextCellValue(_formatDate(c.startDate)),
        TextCellValue(_formatDate(c.endDate)),
        TextCellValue(_formatInstallmentStatus(c.status)),
        IntCellValue(intervalDays),
        TextCellValue(secondaryPhone),
        TextCellValue(guarantorName),
        TextCellValue(guarantorPhone),
        TextCellValue(firstDueFormatted),
        DoubleCellValue(waivedEgp),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      instSheet,
      startRow: 1,
      rowCount: installments.length,
      colCount: 21,
      currencyCols: {4, 5, 6, 9, 10, 11, 20},
      centerCols: {0, 1, 3, 7, 8, 12, 13, 14, 15, 16, 18, 19},
    );
    for (var i = 0; i < installments.length; i++) {
      if (installments[i].status == 'overdue') {
        _styleRow(
          instSheet,
          i + 1,
          21,
          ExcelStyleHelper.dangerRowStyle(isCurrency: false),
        );
      }
    }
    if (installments.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        instSheet,
        rowIndex: installments.length + 1,
        cells: [
          TextCellValue('الإجمالي (${installments.length} عقد)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$insEnd)'),
          FormulaCellValue('SUM(F2:F$insEnd)'),
          FormulaCellValue('SUM(G2:G$insEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(K2:K$insEnd)'),
          FormulaCellValue('SUM(L2:L$insEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(U2:U$insEnd)'),
        ],
        currencyCols: {4, 5, 6, 10, 11, 20},
      );
    }
    _setColumnWidths(instSheet, const [
      20,
      18,
      22,
      16,
      18,
      14,
      18,
      14,
      12,
      16,
      18,
      18,
      14,
      14,
      12,
      18,
      18,
      20,
      16,
      16,
      22,
    ]);

    // ─── Sheet 9: دفعات_التقسيط ─────────────────────────────────────────────
    _appendStyledHeader(paySheet, const [
      'رقم العقد',
      'اسم العميل',
      'تاريخ الدفع',
      'المبلغ (ج.م)',
      'طريقة الدفع',
      'رقم الإيصال',
      'ملاحظات',
      'توجيه الزيادة',
    ], headerStyle);
    for (final p in installmentPayments) {
      final contract = instMap[p.customerInstallmentId];
      final cust = contract != null ? custMap[contract.customerId] : null;
      final rawNotes = p.notes ?? '';
      final isExcessToNext = rawNotes.contains('[EXCESS_TO_NEXT]');
      final cleanNotes = rawNotes
          .replaceAll('[EXCESS_TO_NEXT]', '')
          .replaceAll('[WAIVER_FROM_LAST]', '')
          .trim();
      paySheet.appendRow([
        TextCellValue(p.customerInstallmentId),
        TextCellValue(cust?.name ?? ''),
        TextCellValue(_formatDateTime(p.paidAt)),
        DoubleCellValue(p.amountPiasters / 100.0),
        TextCellValue(
          (p.receiptNumber == 'INTEREST_WAIVER' || p.paymentMethod == 'waiver')
              ? 'خصم سماح / إعفاء'
              : _formatPaymentMethod(p.paymentMethod),
        ),
        TextCellValue(p.receiptNumber ?? ''),
        TextCellValue(cleanNotes),
        TextCellValue(isExcessToNext ? 'القسط التالي' : ''),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      paySheet,
      startRow: 1,
      rowCount: installmentPayments.length,
      colCount: 8,
      currencyCols: {3},
      centerCols: {0, 2, 4, 5, 7},
    );
    if (installmentPayments.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        paySheet,
        rowIndex: installmentPayments.length + 1,
        cells: [
          TextCellValue('الإجمالي (${installmentPayments.length} دفعة)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(D2:D$payEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {3},
      );
    }
    _setColumnWidths(paySheet, const [20, 22, 20, 16, 14, 18, 26, 18]);

    // ─── Sheet 10: المصروفات ────────────────────────────────────────────────
    _appendStyledHeader(expSheet, const [
      'التاريخ',
      'البند',
      'التصنيف',
      'المبلغ (ج.م)',
      'الملاحظات',
      'المسجل',
    ], headerStyle);
    for (final e in expenses) {
      expSheet.appendRow([
        TextCellValue(_formatDate(e.expenseDate)),
        TextCellValue(e.category),
        TextCellValue(
          e.kind == 'supplier_payment' ? 'دفعة مورد' : 'مصروف تشغيلي',
        ),
        DoubleCellValue(e.amount / 100.0),
        TextCellValue(e.note ?? ''),
        TextCellValue(userMap[e.userId] ?? e.userId),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      expSheet,
      startRow: 1,
      rowCount: expenses.length,
      colCount: 6,
      currencyCols: {3},
      centerCols: {0, 2},
    );
    if (expenses.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        expSheet,
        rowIndex: expenses.length + 1,
        cells: [
          TextCellValue('الإجمالي (${expenses.length} مصروف)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(D2:D$expEnd)'),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {3},
      );
    }
    _setColumnWidths(expSheet, const [14, 22, 16, 16, 28, 18]);

    // ─── Sheet 11: المشتريات ────────────────────────────────────────────────
    _appendStyledHeader(purSheet, const [
      'رقم فاتورة الشراء',
      'التاريخ',
      'اسم المورد',
      'الحالة',
      'الإجمالي (ج.م)',
      'المدفوع (ج.م)',
      'المتبقي (ج.م)',
      'حالة الدفع',
      'ملاحظات',
    ], headerStyle);
    for (var i = 0; i < purchases.length; i++) {
      final p = purchases[i];
      final rowNum = i + 2;
      purSheet.appendRow([
        TextCellValue(p.invoiceNumber ?? p.id),
        TextCellValue(_formatDate(p.purchaseDate)),
        TextCellValue(supMap[p.supplierId]?.name ?? p.supplierId),
        TextCellValue(_formatPurchaseStatus(p.status)),
        DoubleCellValue(p.totalAmount / 100.0),
        DoubleCellValue(p.paidAmount / 100.0),
        FormulaCellValue('E$rowNum-F$rowNum'),
        TextCellValue(_formatPaymentStatus(p.paymentStatus)),
        TextCellValue(p.notes ?? ''),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      purSheet,
      startRow: 1,
      rowCount: purchases.length,
      colCount: 9,
      currencyCols: {4, 5, 6},
      centerCols: {0, 1, 3, 7},
    );
    if (purchases.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        purSheet,
        rowIndex: purchases.length + 1,
        cells: [
          TextCellValue('الإجمالي (${purchases.length} فاتورة)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$purEnd)'),
          FormulaCellValue('SUM(F2:F$purEnd)'),
          FormulaCellValue('SUM(G2:G$purEnd)'),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {4, 5, 6},
      );
    }
    _setColumnWidths(purSheet, const [18, 14, 22, 14, 16, 16, 16, 14, 26]);

    // ─── Sheet 12: المرتجعات ────────────────────────────────────────────────
    _appendStyledHeader(retSheet, const [
      'رقم المرتجع',
      'رقم الفاتورة الأصلية',
      'التاريخ',
      'السبب',
      'المبلغ المسترد (ج.م)',
      'طريقة الاسترداد',
      'الكاشير',
    ], headerStyle);
    for (final r in returns) {
      final sale = r.saleId != null ? saleMap[r.saleId] : null;
      retSheet.appendRow([
        TextCellValue(r.id),
        TextCellValue(sale?.shortRef ?? r.saleId ?? ''),
        TextCellValue(_formatDateTime(r.date)),
        TextCellValue(r.reason),
        DoubleCellValue(r.refundAmount / 100.0),
        TextCellValue(_formatPaymentMethod(r.paymentMethod)),
        TextCellValue(userMap[r.cashierId] ?? r.cashierId),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      retSheet,
      startRow: 1,
      rowCount: returns.length,
      colCount: 7,
      currencyCols: {4},
      centerCols: {0, 1, 2, 5},
    );
    if (returns.isNotEmpty) {
      ExcelStyleHelper.appendTotalsRow(
        retSheet,
        rowIndex: returns.length + 1,
        cells: [
          TextCellValue('الإجمالي (${returns.length} مرتجع)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$retEnd)'),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {4},
      );
    }
    _setColumnWidths(retSheet, const [20, 18, 20, 26, 18, 16, 18]);

    // ─── Sheet 13: نواقص_المخزون (Ready-to-Reorder List) ─────────────────────
    final lowStockVariants = variants.where((v) {
      final minS = prodMap[v.productId]?.minStock ?? 5;
      return v.quantity <= minS;
    }).toList();
    _appendStyledHeader(lowStockSheet, const [
      'اسم المنتج',
      'التصنيف',
      'كود الصنف (SKU)',
      'المقاس',
      'اللون',
      'الرصيد الحالي',
      'حد الطلب',
      'العجز المطلوب',
      'سعر التكلفة (ج.م)',
      'تكلفة التوريد التقديرية (ج.م)',
    ], accentHeaderStyle);
    for (var i = 0; i < lowStockVariants.length; i++) {
      final v = lowStockVariants[i];
      final prod = prodMap[v.productId];
      final minS = prod?.minStock ?? 5;
      final rowNum = i + 2;
      lowStockSheet.appendRow([
        TextCellValue(prod?.name ?? v.productId),
        TextCellValue(
          prod != null ? (catMap[prod.categoryId] ?? 'عام') : 'عام',
        ),
        TextCellValue(v.sku),
        TextCellValue(v.size),
        TextCellValue(v.color),
        IntCellValue(v.quantity),
        IntCellValue(minS),
        FormulaCellValue('MAX(1,G$rowNum-F$rowNum)'),
        DoubleCellValue(v.costPrice / 100.0),
        FormulaCellValue('H$rowNum*I$rowNum'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      lowStockSheet,
      startRow: 1,
      rowCount: lowStockVariants.length,
      colCount: 10,
      currencyCols: {8, 9},
      centerCols: {2, 3, 4, 5, 6, 7},
    );
    for (var i = 0; i < lowStockVariants.length; i++) {
      if (lowStockVariants[i].quantity <= 0) {
        _styleRow(
          lowStockSheet,
          i + 1,
          10,
          ExcelStyleHelper.dangerRowStyle(isCurrency: false),
        );
      }
    }
    if (lowStockVariants.isNotEmpty) {
      final lowEnd = lowStockVariants.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        lowStockSheet,
        rowIndex: lowStockVariants.length + 1,
        cells: [
          TextCellValue('الإجمالي (${lowStockVariants.length} صنف ناقص)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(F2:F$lowEnd)'),
          TextCellValue(''),
          FormulaCellValue('SUM(H2:H$lowEnd)'),
          TextCellValue(''),
          FormulaCellValue('SUM(J2:J$lowEnd)'),
        ],
        currencyCols: {9},
      );
    }
    _setColumnWidths(lowStockSheet, const [
      26,
      18,
      20,
      12,
      14,
      14,
      12,
      14,
      18,
      22,
    ]);

    // ─── Sheet 14: الورديات_والدرج ───────────────────────────────────────────
    _appendStyledHeader(shiftsSheet, const [
      'رقم الوردية',
      'الكاشير',
      'تاريخ الفتح',
      'تاريخ الإغلاق',
      'رصيد الافتتاح (ج.م)',
      'الرصيد المتوقع (ج.م)',
      'الرصيد الفعلي (ج.م)',
      'العجز / الزيادة (ج.م)',
      'الحالة',
    ], headerStyle);
    for (final sh in shifts) {
      shiftsSheet.appendRow([
        TextCellValue(sh.id.length >= 8 ? sh.id.substring(0, 8) : sh.id),
        TextCellValue(userMap[sh.cashierId] ?? sh.cashierId),
        TextCellValue(_formatDateTime(sh.openedAt)),
        TextCellValue(sh.closedAt != null ? _formatDateTime(sh.closedAt!) : '-'),
        DoubleCellValue(sh.openingBalance / 100.0),
        DoubleCellValue((sh.expectedBalance ?? 0) / 100.0),
        DoubleCellValue((sh.countedBalance ?? 0) / 100.0),
        DoubleCellValue((sh.difference ?? 0) / 100.0),
        TextCellValue(sh.closedAt == null ? 'مفتوحة' : 'مغلقة'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      shiftsSheet,
      startRow: 1,
      rowCount: shifts.length,
      colCount: 9,
      currencyCols: {4, 5, 6, 7},
      centerCols: {0, 2, 3, 8},
    );
    if (shifts.isNotEmpty) {
      final shEnd = shifts.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        shiftsSheet,
        rowIndex: shifts.length + 1,
        cells: [
          TextCellValue('الإجمالي (${shifts.length} وردية)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$shEnd)'),
          FormulaCellValue('SUM(F2:F$shEnd)'),
          FormulaCellValue('SUM(G2:G$shEnd)'),
          FormulaCellValue('SUM(H2:H$shEnd)'),
          TextCellValue(''),
        ],
        currencyCols: {4, 5, 6, 7},
      );
    }
    _setColumnWidths(shiftsSheet, const [14, 20, 20, 20, 18, 18, 18, 18, 12]);

    // ─── Sheet 15: المحافظ_الإلكترونية ──────────────────────────────────────
    _appendStyledHeader(walletsSheet, const [
      'اسم المحفظة',
      'النوع',
      'رقم الحساب / الهاتف',
      'الرصيد الحالي (ج.م)',
      'الحد الشهري (ج.م)',
      'المستخدم شهرياً (ج.م)',
      'الحالة',
    ], headerStyle);
    for (final w in wallets) {
      walletsSheet.appendRow([
        TextCellValue(w.name),
        TextCellValue(w.providerType),
        TextCellValue(w.phoneOrTerminal),
        DoubleCellValue(w.currentBalance / 100.0),
        DoubleCellValue(w.monthlyLimit / 100.0),
        DoubleCellValue(w.monthlyUsed / 100.0),
        TextCellValue(w.isActive ? 'نشطة' : 'متوقفة'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      walletsSheet,
      startRow: 1,
      rowCount: wallets.length,
      colCount: 7,
      currencyCols: {3, 4, 5},
      centerCols: {1, 2, 6},
    );
    if (wallets.isNotEmpty) {
      final walEnd = wallets.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        walletsSheet,
        rowIndex: wallets.length + 1,
        cells: [
          TextCellValue('الإجمالي (${wallets.length} محفظة)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(D2:D$walEnd)'),
          FormulaCellValue('SUM(E2:E$walEnd)'),
          FormulaCellValue('SUM(F2:F$walEnd)'),
          TextCellValue(''),
        ],
        currencyCols: {3, 4, 5},
      );
    }
    _setColumnWidths(walletsSheet, const [24, 18, 20, 18, 18, 20, 12]);

    // ─── Sheet 16: حركات_المخزن ──────────────────────────────────────────────
    _appendStyledHeader(invLogsSheet, const [
      'التاريخ والوقت',
      'المنتج',
      'كود الصنف (SKU)',
      'نوع الحركة',
      'التغير في الكمية',
      'السبب / المرجع',
      'المستخدم',
    ], headerStyle);
    for (final l in inventoryLogs) {
      final v = variantMap[l.variantId];
      final prod = v != null ? prodMap[v.productId] : null;
      invLogsSheet.appendRow([
        TextCellValue(_formatDateTime(l.createdAt)),
        TextCellValue(prod?.name ?? l.variantId),
        TextCellValue(v?.sku ?? ''),
        TextCellValue(l.type),
        IntCellValue(l.qtyDelta),
        TextCellValue(l.reason ?? l.refType),
        TextCellValue(userMap[l.userId] ?? l.userId),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      invLogsSheet,
      startRow: 1,
      rowCount: inventoryLogs.length,
      colCount: 7,
      centerCols: {0, 2, 3, 4},
    );
    _setColumnWidths(invLogsSheet, const [20, 24, 18, 16, 16, 28, 18]);

    // ─── Sheet 17: تحصيلات_العملاء_والموردين ─────────────────────────────────
    _appendStyledHeader(partyPaySheet, const [
      'النوع',
      'التاريخ والوقت',
      'العميل / المورد',
      'المبلغ (ج.م)',
      'طريقة الدفع',
      'رقم المرجع',
      'ملاحظات',
    ], headerStyle);
    int partyPayCount = 0;
    for (final cp in customerPayments) {
      partyPaySheet.appendRow([
        TextCellValue('تحصيل من عميل'),
        TextCellValue(_formatDateTime(cp.paymentDate)),
        TextCellValue(custMap[cp.customerId]?.name ?? cp.customerId),
        DoubleCellValue(cp.amount / 100.0),
        TextCellValue(_formatPaymentMethod(cp.paymentMethod)),
        TextCellValue(cp.referenceNumber ?? ''),
        TextCellValue(cp.notes ?? ''),
      ]);
      partyPayCount++;
    }
    for (final sp in supplierPayments) {
      partyPaySheet.appendRow([
        TextCellValue('سداد لمورد'),
        TextCellValue(_formatDateTime(sp.paymentDate)),
        TextCellValue(supMap[sp.supplierId]?.name ?? sp.supplierId),
        DoubleCellValue(sp.amount / 100.0),
        TextCellValue(_formatPaymentMethod(sp.paymentMethod)),
        TextCellValue(sp.referenceNumber ?? ''),
        TextCellValue(sp.notes ?? ''),
      ]);
      partyPayCount++;
    }
    ExcelStyleHelper.styleDataRows(
      partyPaySheet,
      startRow: 1,
      rowCount: partyPayCount,
      colCount: 7,
      currencyCols: {3},
      centerCols: {0, 1, 4, 5},
    );
    if (partyPayCount > 0) {
      final ppEnd = partyPayCount + 1;
      ExcelStyleHelper.appendTotalsRow(
        partyPaySheet,
        rowIndex: ppEnd,
        cells: [
          TextCellValue('الإجمالي ($partyPayCount سند)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(D2:D$ppEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
        ],
        currencyCols: {3},
      );
    }
    _setColumnWidths(partyPaySheet, const [18, 20, 24, 18, 16, 18, 26]);

    // ─── Sheet 18: حركات_الدرج ───────────────────────────────────────────────
    _appendStyledHeader(cashMovSheet, const [
      'التاريخ والوقت',
      'الاتجاه',
      'النوع',
      'الطريقة',
      'المبلغ (ج.م)',
      'البيان / الملاحظات',
    ], headerStyle);
    for (final cm in cashMovements) {
      final dt = DateTime.fromMillisecondsSinceEpoch(cm.createdAt);
      cashMovSheet.appendRow([
        TextCellValue(_formatDateTime(dt)),
        TextCellValue(cm.direction == 'in' ? 'وارد للدرج' : 'صادر من الدرج'),
        TextCellValue(cm.type),
        TextCellValue(_formatPaymentMethod(cm.method)),
        DoubleCellValue(cm.amountPiasters / 100.0),
        TextCellValue(cm.notes ?? ''),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      cashMovSheet,
      startRow: 1,
      rowCount: cashMovements.length,
      colCount: 6,
      currencyCols: {4},
      centerCols: {0, 1, 2, 3},
    );
    if (cashMovements.isNotEmpty) {
      final cmEnd = cashMovements.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        cashMovSheet,
        rowIndex: cmEnd,
        cells: [
          TextCellValue('الإجمالي (${cashMovements.length} حركة)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(E2:E$cmEnd)'),
          TextCellValue(''),
        ],
        currencyCols: {4},
      );
    }
    _setColumnWidths(cashMovSheet, const [20, 16, 18, 16, 18, 30]);

    // ─── Sheet 19: الأصناف_الراكدة (0 مبيعات آخر 30 يوم) ──────────────────────
    final since30d = DateTime.now().subtract(const Duration(days: 30));
    final recentVariantIds = <String>{};
    for (final si in validSaleItems) {
      final sale = saleMap[si.saleId];
      if (sale != null && sale.date.isAfter(since30d)) {
        recentVariantIds.add(si.variantId);
      }
    }
    final stagnantVariants = variants
        .where((v) => v.quantity > 0 && !recentVariantIds.contains(v.id))
        .toList();
    _appendStyledHeader(stagnantSheet, const [
      'اسم المنتج',
      'التصنيف',
      'كود الصنف (SKU)',
      'المقاس',
      'اللون',
      'الرصيد المتاح',
      'سعر التكلفة (ج.م)',
      'سعر البيع (ج.م)',
      'رأس المال المجمد (ج.م)',
    ], accentHeaderStyle);
    for (var i = 0; i < stagnantVariants.length; i++) {
      final v = stagnantVariants[i];
      final prod = prodMap[v.productId];
      final rowNum = i + 2;
      stagnantSheet.appendRow([
        TextCellValue(prod?.name ?? v.productId),
        TextCellValue(
          prod != null ? (catMap[prod.categoryId] ?? 'عام') : 'عام',
        ),
        TextCellValue(v.sku),
        TextCellValue(v.size),
        TextCellValue(v.color),
        IntCellValue(v.quantity),
        DoubleCellValue(v.costPrice / 100.0),
        DoubleCellValue(v.sellPrice / 100.0),
        FormulaCellValue('F$rowNum*G$rowNum'),
      ]);
    }
    ExcelStyleHelper.styleDataRows(
      stagnantSheet,
      startRow: 1,
      rowCount: stagnantVariants.length,
      colCount: 9,
      currencyCols: {6, 7, 8},
      centerCols: {2, 3, 4, 5},
    );
    if (stagnantVariants.isNotEmpty) {
      final stEnd = stagnantVariants.length + 1;
      ExcelStyleHelper.appendTotalsRow(
        stagnantSheet,
        rowIndex: stEnd,
        cells: [
          TextCellValue('الإجمالي (${stagnantVariants.length} صنف راكد)'),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(F2:F$stEnd)'),
          TextCellValue(''),
          TextCellValue(''),
          FormulaCellValue('SUM(I2:I$stEnd)'),
        ],
        currencyCols: {8},
      );
    }
    _setColumnWidths(
      stagnantSheet,
      const [26, 18, 20, 12, 14, 14, 18, 18, 22],
    );

    final encoded = excel.encode();
    if (encoded == null) {
      throw Exception('فشل إنشاء ملف الإكسيل الشامل');
    }
    final bytes = Uint8List.fromList(encoded);

    return (
      bytes: bytes,
      meta: ExcelFullExportResult(
        filePath: '',
        sizeBytes: bytes.length,
        sheetCount: 19,
        productsCount: variants.length,
        customersCount: customers.length,
        suppliersCount: suppliers.length,
        salesCount: sales.length,
        installmentsCount: installments.length,
        expensesCount: expenses.length,
      ),
    );
  }

  /// Exports the full linked workbook and saves it to a user-selected file path.
  /// Returns `null` if the user cancels the save dialog.
  Future<ExcelFullExportResult?> exportFullWorkbook() async {
    final built = await buildFullWorkbookBytes();
    final nowStr = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')[0];
    final defaultName = 'Bay3ah_Full_Export_$nowStr.xlsx';
    final path = await _saveFile(
      built.bytes,
      defaultName,
      'حفظ التصدير الشامل للنظام (Excel)',
    );
    if (path == null) return null;
    return ExcelFullExportResult(
      filePath: path,
      sizeBytes: built.bytes.length,
      sheetCount: built.meta.sheetCount,
      productsCount: built.meta.productsCount,
      customersCount: built.meta.customersCount,
      suppliersCount: built.meta.suppliersCount,
      salesCount: built.meta.salesCount,
      installmentsCount: built.meta.installmentsCount,
      expensesCount: built.meta.expensesCount,
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. READY-TO-FILL SHOP MIGRATION TEMPLATE
  // ═══════════════════════════════════════════════════════════════════════════

  Uint8List buildMigrationTemplateBytes() {
    final excel = Excel.createExcel();
    final headerStyle = _headerStyle();
    final accentHeaderStyle = _accentHeaderStyle();

    final infoSheet = excel[sheetInstructions];
    final prodSheet = excel[sheetProducts];
    final custSheet = excel[sheetCustomers];
    final supSheet = excel[sheetSuppliers];
    final instSheet = excel[sheetInstallments];

    excel.setDefaultSheet(sheetInstructions);
    if (excel.tables.containsKey('Sheet1')) {
      excel.delete('Sheet1');
    }

    _appendStyledHeader(infoSheet, const [
      'خطوة',
      'التعليمات والإرشادات لنقل بيانات محلك إلى بيعة',
    ], accentHeaderStyle);
    final instructions = const [
      (
        '1',
        'املأ الشيتات التي تحتاجها فقط (المنتجات والمخزون، العملاء، الموردين، عقود التقسيط).',
      ),
      (
        '2',
        'لا تغيّر أسماء الشيتات في القالب ليتم التعرف عليها تلقائياً، واحذف صفوف الأمثلة قبل الاستيراد أو عدّلها.',
      ),
      ('3', 'الأسعار كلها بالجنيه المصري (مثال: 350 أو 350.50).'),
      (
        '4',
        'في شيت المنتجات: إذا تركت عمود SKU فارغاً سيولّد النظام كوداً فريداً تلقائياً.',
      ),
      (
        '5',
        'في شيت العملاء: رقم الهاتف اختياري (يمكن حفظ العميل بالاسم فقط إذا لم يتوفر رقم)، وعند وجوده يُستخدم كمفتاح ربط فريد؛ اكتب نوع العميل (قطاعي) أو (جملة).',
      ),
      (
        '6',
        'في شيت عقود التقسيط: يمكن ربط العقد بهاتف العميل أو باسمه (وإن لم يكن مسجلاً فسيتم إنشاؤه تلقائياً).',
      ),
      (
        '7',
        'عمود «دورية السداد (أيام)» يحدد نظام القسط المرن: 0 = شهري، 7 = أسبوعي، 15 = نصف شهري، أو أي عدد أيام (1 إلى 365).',
      ),
      (
        '8',
        'هل لديك ملف إكسيل جاهز بأسماء أعمدة مختلفة؟ يمكنك رفعه مباشرة باستخدام «ربط الأعمدة التفاعلي» بدون تعديله!',
      ),
      (
        '9',
        'في شيت عقود التقسيط (طريقتان لحساب الزيادة): (أ) اكتب أصل المبلغ الكاش في «أصل المبلغ قبل التقسيط / الكاش» + اكتب «الإجمالي بالتقسيط» وسيحسب النظام زيادة التقسيط ونسبتها تلقائياً حتى لو عملت خصم أو جبر للقسط! أو (ب) اترك «الإجمالي بالتقسيط» فارغاً واكتب «نسبة التقسيط (%)».',
      ),
      (
        '10',
        'تحديد يوم القسط والخصم: اكتب «تاريخ أول قسط (اختياري)» لتحديد يوم الدفع في الشهر (مثل 2026-12-05)، وعمود «خصم / سماح» لأي مبلغ تنازل عنه المحل (لا يدخل الدرج)، مع إمكانية كتابة «اسم المنتج / البيان» و«ملاحظات».',
      ),
      (
        '11',
        'عمود «المتبقي الحالي»: اتركه فارغاً (أو اكتب المبلغ الكامل) إذا لم يدفع العميل شيئاً بعد، واكتب (0) صراحةً فقط إذا سدد العقد بالكامل؛ ويمكن تسجيل الدفعات السابقة بالتفصيل في شيت «دفعات_الأقساط».',
      ),
      (
        '12',
        'تنسيق البيانات: اكتب التاريخ بصيغة YYYY-MM-DD (مثل 2026-12-05)، واكتب نسبة التقسيط كرقم عادي مثل 20 وليس بتنسيق % في الإكسيل، بدون معادلات، واكتب رقم هاتف واحد في خانة الهاتف.',
      ),
      (
        '13',
        'الدفعات المتعددة لنفس العقد: عند وجود أكثر من دفعة لنفس العميل/العقد، تُكتب كل دفعة في صف مستقل بشيت «دفعات_التقسيط» مع تكرار نفس «رقم العقد»، ووضع «المتبقي الحالي» الصافي في شيت العقود بدون تكرار الخصم.',
      ),
      (
        '14',
        'توجيه الزيادة في شيت «دفعات_الأقساط»: اترك عمود «توجيه الزيادة (اختياري)» فارغاً لترحيل أي مبلغ زائد إلى آخر قسط، أو اكتب «التالي» لخصمه من القسط التالي مباشرة.',
      ),
    ];
    for (final row in instructions) {
      infoSheet.appendRow([TextCellValue(row.$1), TextCellValue(row.$2)]);
    }
    _setColumnWidths(infoSheet, const [10, 82]);

    // Products template
    _appendStyledHeader(prodSheet, const [
      'اسم المنتج',
      'التصنيف',
      'كود الصنف (SKU)',
      'المقاس',
      'اللون',
      'سعر التكلفة (ج.م)',
      'سعر البيع (ج.م)',
      'سعر الجملة (ج.م)',
      'الكمية',
      'حد الطلب',
    ], headerStyle);
    prodSheet.appendRow([
      TextCellValue('تيشيرت بولو قطن'),
      TextCellValue('تيشيرتات'),
      TextCellValue('POLO-BLK-L'),
      TextCellValue('L'),
      TextCellValue('أسود'),
      DoubleCellValue(220),
      DoubleCellValue(350),
      DoubleCellValue(300),
      IntCellValue(25),
      IntCellValue(5),
    ]);
    prodSheet.appendRow([
      TextCellValue('بنطلون جينز سليم'),
      TextCellValue('بناطيل'),
      TextCellValue('JEANS-BLU-34'),
      TextCellValue('34'),
      TextCellValue('أزرق غامق'),
      DoubleCellValue(380),
      DoubleCellValue(590),
      DoubleCellValue(510),
      IntCellValue(15),
      IntCellValue(3),
    ]);
    _setColumnWidths(prodSheet, const [24, 16, 18, 12, 14, 16, 16, 16, 12, 12]);

    // Customers template
    _appendStyledHeader(custSheet, const [
      'اسم العميل',
      'هاتف العميل',
      'النوع',
      'نسبة الخصم (%)',
      'نقاط الولاء',
    ], headerStyle);
    custSheet.appendRow([
      TextCellValue('أحمد محمود'),
      TextCellValue('01012345678'),
      TextCellValue('قطاعي'),
      IntCellValue(0),
      IntCellValue(50),
    ]);
    custSheet.appendRow([
      TextCellValue('محل الأناقة للجملة'),
      TextCellValue('01198765432'),
      TextCellValue('جملة'),
      IntCellValue(10),
      IntCellValue(0),
    ]);
    _setColumnWidths(custSheet, const [24, 18, 14, 16, 14]);

    // Suppliers template
    _appendStyledHeader(supSheet, const [
      'اسم المورد',
      'الهاتف',
      'الشركة',
      'العنوان',
      'الرصيد المستحق (ج.م)',
    ], headerStyle);
    supSheet.appendRow([
      TextCellValue('مصنع النيل للملابس'),
      TextCellValue('01234567890'),
      TextCellValue('شركة النيل للتصنيع'),
      TextCellValue('العاشر من رمضان'),
      DoubleCellValue(15000),
    ]);
    _setColumnWidths(supSheet, const [24, 18, 22, 24, 20]);

    // Installments template
    _appendStyledHeader(instSheet, const [
      'رقم العقد',
      'هاتف العميل',
      'اسم العميل',
      'أصل المبلغ قبل التقسيط / الكاش (ج.م)',
      'المقدم (ج.م)',
      'نسبة التقسيط (%)',
      'عدد الأقساط',
      'دورية السداد (أيام)',
      'المتبقي الحالي (ج.م)',
      'تاريخ البداية',
      'الحالة',
      'هاتف إضافي للعميل',
      'اسم الضامن',
      'هاتف الضامن',
      'الإجمالي بالتقسيط (ج.م - اختياري يغني عن النسبة)',
      'تاريخ أول قسط (اختياري)',
      'خصم / سماح (ج.م - اختياري)',
      'اسم المنتج / البيان',
      'ملاحظات',
    ], headerStyle);
    instSheet.appendRow([
      TextCellValue('C-1001'),
      TextCellValue('01012345678'),
      TextCellValue('أحمد محمود'),
      DoubleCellValue(2400),
      DoubleCellValue(400),
      DoubleCellValue(10),
      IntCellValue(6),
      IntCellValue(0),
      DoubleCellValue(1100),
      TextCellValue(_formatDate(DateTime.now())),
      TextCellValue('نشط'),
      TextCellValue('01122334455'),
      TextCellValue('محمد علي'),
      TextCellValue('01299887766'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue('طقم ملابس'),
      TextCellValue(''),
    ]);
    _setColumnWidths(
      instSheet,
      const [
        14, 18, 22, 18, 14, 16, 14, 18, 18, 16, 12, 18, 20, 16, 24, 20, 20, 22,
        22,
      ],
    );

    // Installment payments template
    final instPaySheet = excel['دفعات_الأقساط'];
    _appendStyledHeader(instPaySheet, const [
      'رقم العقد',
      'اسم العميل',
      'تاريخ الدفع',
      'المبلغ (ج.م)',
      'طريقة الدفع',
      'رقم الإيصال',
      'ملاحظات',
      'توجيه الزيادة (اختياري)',
    ], headerStyle);
    instPaySheet.appendRow([
      TextCellValue('C-1001'),
      TextCellValue('أحمد محمود'),
      TextCellValue(_formatDate(DateTime.now())),
      DoubleCellValue(1100),
      TextCellValue('نقدي'),
      TextCellValue('REC-101'),
      TextCellValue('دفعات سابقة مسددة قبل الترحيل'),
      TextCellValue(''),
    ]);
    _setColumnWidths(instPaySheet, const [14, 22, 16, 16, 14, 16, 28, 22]);

    final encoded = excel.encode();
    if (encoded == null) {
      throw Exception('فشل إنشاء قالب النقل');
    }
    return Uint8List.fromList(encoded);
  }

  /// Saves the migration template `.xlsx` to a user-chosen path.
  Future<String?> exportMigrationTemplate() async {
    final bytes = buildMigrationTemplateBytes();
    return _saveFile(
      bytes,
      'Bay3ah_Import_Template.xlsx',
      'حفظ قالب نقل البيانات الجاهز (Excel)',
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. WORKBOOK INSPECTION & SMART COLUMN MAPPER
  // ═══════════════════════════════════════════════════════════════════════════

  /// Inspects any arbitrary `.xlsx` file so the UI can show sheets, headers,
  /// sample rows, and suggested column mappings.
  ExcelWorkbookInspection inspectWorkbook(Uint8List bytes) {
    final workbook = SafeExcelReader.read(bytes);
    final infos = <ExcelSheetInfo>[];

    for (final entry in workbook.sheets.entries) {
      final name = entry.key;
      final rows = entry.value;
      if (name == sheetInstructions || name == sheetDashboard) continue;
      if (rows.isEmpty) continue;

      final headerRowIdx = _detectHeaderRowIndex(rows);
      final info = buildSheetInfoFromRows(
        name,
        rows,
        headerRowIndex: headerRowIdx,
      );
      if (info != null) {
        infos.add(info);
      }
    }

    return ExcelWorkbookInspection(sheets: infos);
  }

  /// Rebuilds [ExcelSheetInfo] for a manually chosen [headerRowIndex] (0-based).
  ExcelSheetInfo rebuildSheetInfoWithHeaderRow(
    ExcelSheetInfo sheet,
    int headerRowIndex,
  ) {
    final rows = sheet.rawRows;
    if (rows.isEmpty) return sheet;
    final clamped = headerRowIndex.clamp(0, rows.length - 1);
    return buildSheetInfoFromRows(
          sheet.name,
          rows,
          headerRowIndex: clamped,
        ) ??
        sheet;
  }

  ExcelSheetInfo? buildSheetInfoFromRows(
    String name,
    List<List<String>> rows, {
    int headerRowIndex = 0,
  }) {
    if (rows.isEmpty) return null;
    final safeIdx = headerRowIndex.clamp(0, rows.length - 1);
    final headerRow = rows[safeIdx];
    final headers = <String>[];
    for (var i = 0; i < headerRow.length; i++) {
      final txt = _cleanText(headerRow[i]);
      headers.add(txt.isEmpty ? 'عمود ${i + 1}' : txt);
    }

    // Trim trailing empty columns
    while (headers.isNotEmpty &&
        headers.last.startsWith('عمود ') &&
        rows
            .skip(safeIdx + 1)
            .every(
              (r) =>
                  headers.length - 1 >= r.length ||
                  _cleanText(r[headers.length - 1]).isEmpty,
            )) {
      headers.removeLast();
    }
    if (headers.isEmpty) return null;

    final samples = <List<String>>[];
    int nonEmptyCount = 0;
    for (var r = safeIdx + 1; r < rows.length; r++) {
      final row = rows[r];
      final values = List<String>.generate(
        headers.length,
        (c) => c < row.length ? _cleanText(row[c]) : '',
      );
      if (_isRowEmpty(values)) continue;
      nonEmptyCount++;
      if (samples.length < 3) {
        samples.add(values);
      }
    }

    return ExcelSheetInfo(
      name: name,
      headers: headers,
      sampleRows: samples,
      dataRowCount: nonEmptyCount,
      detectedEntity: _detectEntityFromSheet(name, headers),
      headerRowIndex: safeIdx,
      rawRows: rows,
    );
  }

  static const List<String> _headerDetectionKeywords = [
    'اسم',
    'منتج',
    'صنف',
    'تصنيف',
    'قسم',
    'كود',
    'باركود',
    'sku',
    'مقاس',
    'لون',
    'تكلفة',
    'سعر',
    'بيع',
    'جملة',
    'كمية',
    'رصيد',
    'حد الطلب',
    'عميل',
    'هاتف',
    'موبايل',
    'تليفون',
    'نوع',
    'خصم',
    'نقاط',
    'مورد',
    'شركة',
    'عنوان',
    'اجمالي',
    'مقدم',
    'فائدة',
    'اقساط',
    'شهور',
    'دورية',
    'متبقي',
    'مدفوع',
    'مسدد',
    'ضامن',
    'تاريخ',
    'حالة',
    'بند',
    'مبلغ',
    'فاتورة',
    'product',
    'name',
    'price',
    'cost',
    'sell',
    'qty',
    'quantity',
    'phone',
    'mobile',
    'customer',
    'supplier',
    'total',
    'remaining',
    'date',
    'amount',
    'category',
  ];

  int _detectHeaderRowIndex(List<List<String>> rows) {
    final limit = rows.length < 5 ? rows.length : 5;
    var bestIdx = 0;
    var bestScore = -1;

    for (var r = 0; r < limit; r++) {
      final row = rows[r];
      final nonEmptyCells = row
          .map(_cleanText)
          .where((c) => c.isNotEmpty)
          .toList();
      if (nonEmptyCells.isEmpty) continue;

      var keywordMatches = 0;
      for (final cell in nonEmptyCells) {
        final norm = _normalizeHeader(cell);
        if (_matchesAny(norm, _headerDetectionKeywords)) {
          keywordMatches++;
        }
      }

      // Penalize single-cell title/banner rows when multi-column rows exist
      final isBanner = nonEmptyCells.length == 1;
      final score =
          (isBanner ? 0 : 20) + (keywordMatches * 10) + nonEmptyCells.length;
      if (score > bestScore) {
        bestScore = score;
        bestIdx = r;
      }
    }
    return bestIdx;
  }

  /// Suggests initial column mapping for [entity] based on Arabic/English synonyms.
  ExcelColumnMapping suggestMapping(
    ExcelSheetInfo sheet,
    ExcelImportEntity entity,
  ) {
    final map = <String, int?>{};
    final specs = fieldSpecsFor(entity);
    for (final spec in specs) {
      map[spec.key] = null;
    }

    final normalizedHeaders = sheet.headers
        .map((h) => _normalizeHeader(h))
        .toList();

    for (var i = 0; i < normalizedHeaders.length; i++) {
      final h = normalizedHeaders[i];
      if (h.isEmpty) continue;

      switch (entity) {
        case ExcelImportEntity.products:
          if (map['productName'] == null &&
              _matchesAny(h, [
                'منتج',
                'صنف',
                'موديل',
                'product',
                'item',
                'name',
              ]) &&
              !_matchesAny(h, [
                'كود',
                'sku',
                'barcode',
                'باركود',
                'تصنيف',
                'عميل',
                'مورد',
              ])) {
            map['productName'] = i;
          } else if (map['categoryName'] == null &&
              _matchesAny(h, ['تصنيف', 'قسم', 'فئة', 'category', 'dept'])) {
            map['categoryName'] = i;
          } else if (map['sku'] == null &&
              _matchesAny(h, ['sku', 'كود', 'باركود', 'barcode', 'code'])) {
            map['sku'] = i;
          } else if (map['size'] == null &&
              _matchesAny(h, ['مقاس', 'قياس', 'size'])) {
            map['size'] = i;
          } else if (map['color'] == null &&
              _matchesAny(h, ['لون', 'color', 'colour'])) {
            map['color'] = i;
          } else if (map['costPrice'] == null &&
              _matchesAny(h, ['تكلفة', 'شراء', 'cost', 'buy']) &&
              !_matchesAny(h, ['قيمة المخزون', 'اجمالي'])) {
            map['costPrice'] = i;
          } else if (map['wholesalePrice'] == null &&
              _matchesAny(h, ['جملة', 'جمله', 'wholesale'])) {
            map['wholesalePrice'] = i;
          } else if (map['sellPrice'] == null &&
              _matchesAny(h, [
                'بيع',
                'قطاعي',
                'سعر',
                'sell',
                'sale',
                'retail',
                'price',
              ]) &&
              !_matchesAny(h, ['تكلفة', 'جملة', 'جمله', 'قيمة المخزون'])) {
            map['sellPrice'] = i;
          } else if (map['quantity'] == null &&
              _matchesAny(h, [
                'كمية',
                'كميه',
                'جرد',
                'رصيد',
                'مخزون',
                'qty',
                'quantity',
                'stock',
              ]) &&
              !_matchesAny(h, ['قيمة', 'حد'])) {
            map['quantity'] = i;
          } else if (map['minStock'] == null &&
              _matchesAny(h, ['حد الطلب', 'حد ادنى', 'تنبيه', 'min'])) {
            map['minStock'] = i;
          }
          break;

        case ExcelImportEntity.customers:
          if (map['phone'] == null &&
              _matchesAny(h, [
                'هاتف',
                'موبايل',
                'تليفون',
                'جوال',
                'phone',
                'mobile',
                'tel',
              ])) {
            map['phone'] = i;
          } else if (map['name'] == null &&
              _matchesAny(h, ['اسم', 'عميل', 'customer', 'client', 'name'])) {
            map['name'] = i;
          } else if (map['customerType'] == null &&
              _matchesAny(h, ['نوع', 'فئة', 'type', 'tier'])) {
            map['customerType'] = i;
          } else if (map['discountPercent'] == null &&
              _matchesAny(h, ['خصم', 'discount'])) {
            map['discountPercent'] = i;
          } else if (map['loyaltyPoints'] == null &&
              _matchesAny(h, ['نقاط', 'ولاء', 'points', 'loyalty'])) {
            map['loyaltyPoints'] = i;
          }
          break;

        case ExcelImportEntity.suppliers:
          if (map['phone'] == null &&
              _matchesAny(h, ['هاتف', 'موبايل', 'تليفون', 'phone', 'mobile'])) {
            map['phone'] = i;
          } else if (map['companyName'] == null &&
              _matchesAny(h, ['شركة', 'شركه', 'مصنع', 'company'])) {
            map['companyName'] = i;
          } else if (map['address'] == null &&
              _matchesAny(h, ['عنوان', 'address', 'location'])) {
            map['address'] = i;
          } else if (map['balance'] == null &&
              _matchesAny(h, ['رصيد', 'مستحق', 'مديونية', 'balance', 'due'])) {
            map['balance'] = i;
          } else if (map['name'] == null &&
              _matchesAny(h, ['اسم', 'مورد', 'supplier', 'vendor', 'name'])) {
            map['name'] = i;
          }
          break;

        case ExcelImportEntity.installments:
          if (map['contractId'] == null &&
              _matchesAny(h, ['رقم العقد', 'contract', 'contract id', 'id العقد'])) {
            map['contractId'] = i;
          } else if (map['secondaryPhone'] == null &&
              _matchesAny(h, [
                'هاتف اضافي',
                'رقم اضافي',
                'هاتف بديل',
                'موبايل اضافي',
                'secondary',
                'alt phone',
              ])) {
            map['secondaryPhone'] = i;
          } else if (map['guarantorPhone'] == null &&
              _matchesAny(h, [
                'هاتف الضامن',
                'رقم الضامن',
                'موبايل الضامن',
                'guarantor phone',
              ])) {
            map['guarantorPhone'] = i;
          } else if (map['guarantorName'] == null &&
              _matchesAny(h, [
                'اسم الضامن',
                'الضامن',
                'ضامن',
                'كفيل',
                'guarantor',
              ])) {
            map['guarantorName'] = i;
          } else if (map['productDescription'] == null &&
              _matchesAny(h, [
                'اسم المنتج',
                'المنتج',
                'السلعة',
                'البيان',
                'الصنف',
                'product',
                'item',
              ])) {
            map['productDescription'] = i;
          } else if (map['notes'] == null &&
              _matchesAny(h, ['ملاحظات', 'ملاحظة', 'notes', 'note'])) {
            map['notes'] = i;
          } else if (map['customerPhone'] == null &&
              _matchesAny(h, ['هاتف', 'موبايل', 'تليفون', 'phone', 'mobile']) &&
              !_matchesAny(h, ['اضافي', 'بديل', 'ضامن', 'guarantor', 'secondary'])) {
            map['customerPhone'] = i;
          } else if (map['customerName'] == null &&
              _matchesAny(h, ['اسم', 'عميل', 'customer', 'name']) &&
              !_matchesAny(h, ['ضامن', 'guarantor'])) {
            map['customerName'] = i;
          } else if (map['totalAfterInterest'] == null &&
              _matchesAny(h, [
                'الاجمالي بالتقسيط',
                'الإجمالي بالتقسيط',
                'الاجمالي بعد الفائدة',
                'الإجمالي بعد الفائدة',
                'المبلغ بعد النسبة',
                'بعد النسبة',
                'بعد الفائدة',
                'الاجمالي بعد الزيادة',
                'بعد الزيادة',
                'total after interest',
              ])) {
            map['totalAfterInterest'] = i;
          } else if (map['firstDueDate'] == null &&
              _matchesAny(h, [
                'تاريخ اول قسط',
                'اول قسط',
                'first due',
              ])) {
            map['firstDueDate'] = i;
          } else if (map['waivedAmount'] == null &&
              _matchesAny(h, [
                'خصم سماح',
                'سماح',
                'تنازل',
                'waived',
              ])) {
            map['waivedAmount'] = i;
          } else if (map['total'] == null &&
              _matchesAny(h, [
                'اصل المبلغ',
                'أصل المبلغ',
                'قبل التقسيط',
                'الكاش',
                'اجمالي',
                'إجمالي',
                'قيمة العقد',
                'فاتورة',
                'total',
              ]) &&
              !_matchesAny(h, ['مسدد', 'مدفوع', 'رقم', 'number', 'id'])) {
            map['total'] = i;
          } else if (map['downPayment'] == null &&
              _matchesAny(h, ['مقدم', 'دفعة اولى', 'down'])) {
            map['downPayment'] = i;
          } else if (map['interestPercent'] == null &&
              _matchesAny(h, [
                'نسبة التقسيط',
                'نسبه التقسيط',
                'زيادة التقسيط',
                'فائدة',
                'فائده',
                'نسبة',
                'interest',
                'rate',
              ])) {
            map['interestPercent'] = i;
          } else if (map['intervalDays'] == null &&
              _matchesAny(h, [
                'دورية',
                'فترة السداد',
                'ايام السداد',
                'interval',
                'period',
                'days',
              ])) {
            map['intervalDays'] = i;
          } else if (map['durationMonths'] == null &&
              _matchesAny(h, [
                'عدد الاقساط',
                'اقساط',
                'شهور',
                'أشهر',
                'اشهر',
                'مدة',
                'months',
                'duration',
                'installments',
              ])) {
            map['durationMonths'] = i;
          } else if (map['remaining'] == null &&
              _matchesAny(h, ['متبقي', 'باقي', 'remaining', 'balance'])) {
            map['remaining'] = i;
          } else if (map['paidAmount'] == null &&
              _matchesAny(h, ['مدفوع', 'مسدد', 'paid']) &&
              !_matchesAny(h, ['مقدم', 'down'])) {
            map['paidAmount'] = i;
          } else if (map['startDate'] == null &&
              _matchesAny(h, [
                'تاريخ البداية',
                'بداية',
                'تاريخ',
                'start',
                'date',
              ]) &&
              !_matchesAny(h, ['نهاية', 'end'])) {
            map['startDate'] = i;
          } else if (map['status'] == null &&
              _matchesAny(h, ['حالة', 'حاله', 'status'])) {
            map['status'] = i;
          }
          break;

        case ExcelImportEntity.installmentPayments:
          if (map['contractId'] == null &&
              _matchesAny(h, ['رقم العقد', 'contract', 'contract id', 'id العقد'])) {
            map['contractId'] = i;
          } else if (map['customerName'] == null &&
              _matchesAny(h, ['اسم العميل', 'عميل', 'customer', 'name'])) {
            map['customerName'] = i;
          } else if (map['paidAt'] == null &&
              _matchesAny(h, ['تاريخ الدفع', 'تاريخ', 'paid at', 'date'])) {
            map['paidAt'] = i;
          } else if (map['amount'] == null &&
              _matchesAny(h, ['المبلغ', 'قيمة الدفع', 'amount', 'paid'])) {
            map['amount'] = i;
          } else if (map['paymentMethod'] == null &&
              _matchesAny(h, ['طريقة الدفع', 'دفع', 'payment', 'method'])) {
            map['paymentMethod'] = i;
          } else if (map['receiptNumber'] == null &&
              _matchesAny(h, ['رقم الايصال', 'رقم الإيصال', 'receipt', 'reference'])) {
            map['receiptNumber'] = i;
          } else if (map['notes'] == null &&
              _matchesAny(h, ['ملاحظات', 'بيان', 'ملاحظة', 'notes'])) {
            map['notes'] = i;
          } else if (map['excessDestination'] == null &&
              _matchesAny(h, [
                'توجيه الزيادة',
                'توجيه الزياده',
                'excessdestination',
                'excess destination',
              ])) {
            map['excessDestination'] = i;
          }
          break;

        case ExcelImportEntity.expenses:
          if (map['category'] == null &&
              _matchesAny(h, [
                'بند',
                'تصنيف',
                'مصروف',
                'نوع',
                'category',
                'title',
              ])) {
            map['category'] = i;
          } else if (map['amount'] == null &&
              _matchesAny(h, ['مبلغ', 'قيمة', 'قيمة المصروف', 'amount'])) {
            map['amount'] = i;
          } else if (map['expenseDate'] == null &&
              _matchesAny(h, ['تاريخ', 'date'])) {
            map['expenseDate'] = i;
          } else if (map['notes'] == null &&
              _matchesAny(h, ['ملاحظ', 'بيان', 'وصف', 'note'])) {
            map['notes'] = i;
          }
          break;

        case ExcelImportEntity.historicalSales:
          if (map['total'] == null &&
              _matchesAny(h, ['اجمالي', 'إجمالي', 'مبلغ', 'total', 'amount'])) {
            map['total'] = i;
          } else if (map['shortRef'] == null &&
              _matchesAny(h, ['رقم', 'فاتورة', 'مرجع', 'ref', 'invoice'])) {
            map['shortRef'] = i;
          } else if (map['paymentMethod'] == null &&
              _matchesAny(h, ['دفع', 'طريقة', 'payment', 'method'])) {
            map['paymentMethod'] = i;
          } else if (map['date'] == null && _matchesAny(h, ['تاريخ', 'date'])) {
            map['date'] = i;
          } else if (map['customerName'] == null &&
              _matchesAny(h, ['عميل', 'زبون', 'customer'])) {
            map['customerName'] = i;
          }
          break;
      }
    }

    return ExcelColumnMapping(
      sheetName: sheet.name,
      entity: entity,
      fieldToColumnIndex: map,
      headerRowIndex: sheet.headerRowIndex,
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 5. PRE-COMMIT ANALYSIS (MULTI-SHEET & CUSTOM MAPPED SHEET)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Analyzes all recognized sheets in a multi-sheet workbook (Bay3ah template
  /// or full export) at once and reports conflicts + validation issues.
  Future<WorkbookImportPreview> analyzeMultiSheetWorkbook(
    Uint8List bytes, {
    bool lenientMode = false,
  }) async {
    final inspection = inspectWorkbook(bytes);
    final mappings = <ExcelColumnMapping>[];
    final seenEntities = <ExcelImportEntity>{};

    for (final sheetInfo in inspection.sheets) {
      final entity = sheetInfo.detectedEntity;
      if (entity == null || seenEntities.contains(entity)) continue;
      seenEntities.add(entity);
      mappings.add(suggestMapping(sheetInfo, entity));
    }

    return analyzeWithMappings(bytes, mappings, lenientMode: lenientMode);
  }

  /// Analyzes a single arbitrary sheet using user-selected column mappings.
  Future<WorkbookImportPreview> analyzeSheetWithMapping(
    Uint8List bytes,
    ExcelColumnMapping mapping, {
    bool lenientMode = false,
  }) {
    return analyzeWithMappings(bytes, [mapping], lenientMode: lenientMode);
  }

  /// Core analyzer supporting 1 or many sheets with explicit column mappings.
  Future<WorkbookImportPreview> analyzeWithMappings(
    Uint8List bytes,
    List<ExcelColumnMapping> mappings, {
    bool lenientMode = false,
  }) async {
    final workbook = SafeExcelReader.read(bytes);

    final newProducts = <MigrationProductRow>[];
    final productConflicts = <MigrationProductConflict>[];
    final newCustomers = <MigrationCustomerRow>[];
    final customerConflicts = <MigrationCustomerConflict>[];
    final newSuppliers = <MigrationSupplierRow>[];
    final supplierConflicts = <MigrationSupplierConflict>[];
    final newInstallments = <MigrationInstallmentRow>[];
    final newInstallmentPayments = <MigrationInstallmentPaymentRow>[];
    final newExpenses = <MigrationExpenseRow>[];
    final newHistoricalSales = <MigrationHistoricalSaleRow>[];
    final issues = <ExcelRowIssue>[];

    // Preload existing lookup maps from DB
    final existingVariants = await (_db.select(
      _db.productVariants,
    )..where((v) => v.deletedAt.isNull())).get();
    final existingProducts = await (_db.select(
      _db.products,
    )..where((p) => p.deletedAt.isNull())).get();
    final existingCustomers = await (_db.select(
      _db.customers,
    )..where((c) => c.deletedAt.isNull())).get();
    final existingSuppliers = await (_db.select(
      _db.suppliers,
    )..where((s) => s.deletedAt.isNull())).get();

    final prodNameById = {for (final p in existingProducts) p.id: p.name};
    final variantBySku = {
      for (final v in existingVariants) v.sku.trim().toLowerCase(): v,
    };
    final customerByPhone = {
      for (final c in existingCustomers) _normalizePhone(c.phone): c,
    };
    final supplierByKey = <String, Supplier>{};
    for (final s in existingSuppliers) {
      supplierByKey[s.name.trim().toLowerCase()] = s;
      final ph = _normalizePhone(s.phone ?? '');
      if (ph.isNotEmpty) {
        supplierByKey['phone:$ph'] = s;
      }
    }

    // Track in-file duplicates cleanly
    final seenSkusInFile = <String, String>{};
    final seenPhonesInFile = <String>{};
    final seenSuppliersInFile = <String>{};

    for (final mapping in mappings) {
      final rows = workbook.sheets[mapping.sheetName];
      if (rows == null || rows.length <= mapping.headerRowIndex + 1) continue;

      switch (mapping.entity) {
        case ExcelImportEntity.products:
          _parseProductsSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            variantBySku: variantBySku,
            prodNameById: prodNameById,
            seenSkuToProductName: seenSkusInFile,
            newProducts: newProducts,
            conflicts: productConflicts,
            issues: issues,
            lenientMode: lenientMode,
          );
          break;
        case ExcelImportEntity.customers:
          _parseCustomersSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            customerByPhone: customerByPhone,
            seenPhonesInFile: seenPhonesInFile,
            newCustomers: newCustomers,
            conflicts: customerConflicts,
            issues: issues,
            lenientMode: lenientMode,
          );
          break;
        case ExcelImportEntity.suppliers:
          _parseSuppliersSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            supplierByKey: supplierByKey,
            seenSuppliersInFile: seenSuppliersInFile,
            newSuppliers: newSuppliers,
            conflicts: supplierConflicts,
            issues: issues,
          );
          break;
        case ExcelImportEntity.installments:
          _parseInstallmentsSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            newInstallments: newInstallments,
            issues: issues,
          );
          break;
        case ExcelImportEntity.installmentPayments:
          _parseInstallmentPaymentsSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            newInstallmentPayments: newInstallmentPayments,
            issues: issues,
          );
          break;
        case ExcelImportEntity.expenses:
          _parseExpensesSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            newExpenses: newExpenses,
            issues: issues,
            lenientMode: lenientMode,
          );
          break;
        case ExcelImportEntity.historicalSales:
          _parseHistoricalSalesSheet(
            rows: rows,
            sheetName: mapping.sheetName,
            colMap: mapping.fieldToColumnIndex,
            headerRowIndex: mapping.headerRowIndex,
            newSales: newHistoricalSales,
            issues: issues,
            lenientMode: lenientMode,
          );
          break;
      }
    }

    if (newInstallments.isNotEmpty) {
      final instSheetName = mappings
              .where((m) => m.entity == ExcelImportEntity.installments)
              .map((m) => m.sheetName)
              .firstOrNull ??
          'عقود_التقسيط';
      final existingInsts = await (_db.select(_db.customerInstallments)
            ..where((t) => t.deletedAt.isNull()))
          .get();
      final existingCusts = await (_db.select(_db.customers)
            ..where((t) => t.deletedAt.isNull()))
          .get();
      final metaRow = await (_db.select(_db.appMeta)
            ..where((t) => t.key.equals('installment_promissory_notes')))
          .getSingleOrNull();
      final existingMigratedIds = <String>{};
      if (metaRow != null && metaRow.value.isNotEmpty) {
        try {
          final decoded = jsonDecode(metaRow.value);
          if (decoded is Map) {
            for (final v in decoded.values) {
              if (v is Map && v['migratedContractId'] != null) {
                existingMigratedIds.add(v['migratedContractId'].toString());
              }
            }
          }
        } catch (_) {}
      }

      final existingByContractRef = <String>{
        for (final c in existingInsts) ...[c.id, c.saleId],
        ...existingMigratedIds,
      };
      final custIdByPhone = <String, String>{
        for (final c in existingCusts)
          if (c.phone.isNotEmpty) _normalizePhone(c.phone): c.id,
      };
      final custIdByName = <String, String>{
        for (final c in existingCusts) _normalizeHeader(c.name): c.id,
      };

      for (final inst in newInstallments) {
        if (inst.contractId != null &&
            inst.contractId!.isNotEmpty &&
            existingByContractRef.contains(inst.contractId!)) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.installments,
              sheetName: instSheetName,
              rowNumber: inst.rowNumber,
              severity: ExcelIssueSeverity.warning,
              message:
                  'شيت «$instSheetName» - صف ${inst.rowNumber}: رقم العقد (${inst.contractId}) موجود مسبقاً — لن تتغير شروط العقد القائم وسيتم ربط الدفعات الجديدة فقط؛ لتعديل بيانات العقد استخدم شاشة تفاصيل العقد داخل البرنامج.',
            ),
          );
          continue;
        }
        final matchedCustId = inst.customerPhone.isNotEmpty
            ? custIdByPhone[inst.customerPhone]
            : custIdByName[_normalizeHeader(inst.customerName)];
        if (matchedCustId != null) {
          final hasDuplicate = existingInsts.any(
            (c) =>
                c.customerId == matchedCustId &&
                c.totalPiasters == inst.totalPiasters &&
                c.startDate.year == inst.startDate.year &&
                c.startDate.month == inst.startDate.month &&
                c.startDate.day == inst.startDate.day,
          );
          if (hasDuplicate) {
            issues.add(
              ExcelRowIssue(
                entity: ExcelImportEntity.installments,
                sheetName: instSheetName,
                rowNumber: inst.rowNumber,
                severity: ExcelIssueSeverity.warning,
                message:
                    'شيت «$instSheetName» - صف ${inst.rowNumber}: تم اكتشاف عقد مكرر لنفس العميل (${inst.customerName}) بنفس المبلغ والتاريخ؛ تأكد من عدم استيراد الشيت مرتين بالخطأ.',
              ),
            );
          }
        }
      }
    }

    final installmentPaymentConflicts = <MigrationInstallmentPaymentConflict>[];
    var filteredNewInstallmentPayments = newInstallmentPayments;
    if (newInstallmentPayments.isNotEmpty) {
      final paySheetName = mappings
              .where((m) => m.entity == ExcelImportEntity.installmentPayments)
              .map((m) => m.sheetName)
              .firstOrNull ??
          'دفعات_التقسيط';
      final existingInsts = await (_db.select(_db.customerInstallments)
            ..where((t) => t.deletedAt.isNull()))
          .get();
      final contractIdByRef = <String, String>{
        for (final c in existingInsts) ...{c.id: c.id, c.saleId: c.id},
      };
      final metaRow = await (_db.select(_db.appMeta)
            ..where((t) => t.key.equals('installment_promissory_notes')))
          .getSingleOrNull();
      if (metaRow != null && metaRow.value.isNotEmpty) {
        try {
          final decoded = jsonDecode(metaRow.value);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              if (entry.value is Map &&
                  (entry.value as Map)['migratedContractId'] != null) {
                contractIdByRef[(entry.value as Map)['migratedContractId']
                    .toString()] = entry.key.toString();
              }
            }
          }
        } catch (_) {}
      }

      final existingPays = await (_db.select(_db.installmentPayments)
            ..where((t) => t.deletedAt.isNull()))
          .get();
      final existingPaysByContract = <String, List<InstallmentPayment>>{};
      for (final p in existingPays) {
        existingPaysByContract
            .putIfAbsent(p.customerInstallmentId, () => [])
            .add(p);
      }

      final remainingPayments = <MigrationInstallmentPaymentRow>[];
      for (final payment in newInstallmentPayments) {
        final targetId = contractIdByRef[payment.contractId];
        if (targetId == null) {
          remainingPayments.add(payment);
          continue;
        }
        final candidates = existingPaysByContract[targetId];
        if (candidates == null || candidates.isEmpty) {
          remainingPayments.add(payment);
          continue;
        }

        final rec = payment.receiptNumber?.trim() ?? '';
        var matchIndex = -1;
        if (rec.isNotEmpty) {
          matchIndex = candidates.indexWhere(
            (p) => (p.receiptNumber?.trim() ?? '') == rec,
          );
        }
        if (matchIndex < 0) {
          final sig = _paymentSignatureKey(
            payment.paidAt,
            payment.amountPiasters,
            payment.paymentMethod,
          );
          matchIndex = candidates.indexWhere(
            (p) =>
                _paymentSignatureKey(
                  p.paidAt,
                  p.amountPiasters,
                  p.paymentMethod,
                ) ==
                sig,
          );
        }

        if (matchIndex >= 0) {
          final matched = candidates.removeAt(matchIndex);
          installmentPaymentConflicts.add(
            MigrationInstallmentPaymentConflict(
              row: payment,
              existingPaymentId: matched.id,
              existingContractId: targetId,
              existingAmountPiasters: matched.amountPiasters,
              existingPaidAt: matched.paidAt,
              existingPaymentMethod: matched.paymentMethod,
              existingReceiptNumber: matched.receiptNumber,
              action: ExcelConflictAction.skip,
            ),
          );
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.installmentPayments,
              sheetName: paySheetName,
              rowNumber: payment.rowNumber,
              severity: ExcelIssueSeverity.warning,
              message:
                  'شيت «$paySheetName» - صف ${payment.rowNumber}: توجد دفعة مطابقة مسجلة مسبقاً على هذا العقد — سيتم تخطيها تلقائياً عند التنفيذ لمنع التكرار',
            ),
          );
        } else {
          remainingPayments.add(payment);
        }
      }
      filteredNewInstallmentPayments = remainingPayments;
    }

    return WorkbookImportPreview(
      newProducts: newProducts,
      productConflicts: productConflicts,
      newCustomers: newCustomers,
      customerConflicts: customerConflicts,
      newSuppliers: newSuppliers,
      supplierConflicts: supplierConflicts,
      newInstallments: newInstallments,
      newInstallmentPayments: filteredNewInstallmentPayments,
      installmentPaymentConflicts: installmentPaymentConflicts,
      newExpenses: newExpenses,
      newHistoricalSales: newHistoricalSales,
      issues: issues,
    );
  }

  static String _paymentSignatureKey(
    DateTime paidAt,
    int amountPiasters,
    String paymentMethod,
  ) {
    final dayKey =
        '${paidAt.year}-${paidAt.month.toString().padLeft(2, '0')}-${paidAt.day.toString().padLeft(2, '0')}';
    return '$dayKey|$amountPiasters|${paymentMethod.trim().toLowerCase()}';
  }

  static bool _consumeMatchingPayment({
    required String contractId,
    required DateTime paidAt,
    required int amountPiasters,
    required String paymentMethod,
    required String? receiptNumber,
    required Map<String, Map<String, int>> sigCountsByContract,
    required Map<String, Map<String, int>> receiptCountsByContract,
  }) {
    final sig = _paymentSignatureKey(paidAt, amountPiasters, paymentMethod);
    final sigMap = sigCountsByContract[contractId];
    final sigCount = sigMap?[sig] ?? 0;
    final rec = receiptNumber?.trim() ?? '';
    final recMap = receiptCountsByContract[contractId];
    final recCount = rec.isNotEmpty ? (recMap?[rec] ?? 0) : 0;
    if (sigCount <= 0 && recCount <= 0) return false;
    if (sigCount > 0 && sigMap != null) {
      sigMap[sig] = sigCount - 1;
    }
    if (recCount > 0 && recMap != null) {
      recMap[rec] = recCount - 1;
    }
    return true;
  }

  void _parseProductsSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required Map<String, ProductVariant> variantBySku,
    required Map<String, String> prodNameById,
    required Map<String, String> seenSkuToProductName,
    required List<MigrationProductRow> newProducts,
    required List<MigrationProductConflict> conflicts,
    required List<ExcelRowIssue> issues,
    bool lenientMode = false,
  }) {
    final cName = colMap['productName'];
    final cSell = colMap['sellPrice'];
    if (cName == null) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.products,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - عمود «اسم المنتج»: العمود غير مربوط. التوجيه: اختر العمود الذي يحتوي على اسم المنتج من قائمة الربط.',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      final prodName = _valueAt(row, cName);
      if (prodName.isEmpty) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.products,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «اسم المنتج»: القيمة فارغة. التوجيه: أدخل اسم المنتج أو احذف الصف الفارغ.',
          ),
        );
        continue;
      }

      final catName = _valueAt(row, colMap['categoryName']);
      var sku = _valueAt(row, colMap['sku']);
      if (sku.isEmpty) {
        sku = 'MIG-${_uuid.v4().substring(0, 8).toUpperCase()}';
        if (lenientMode) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.products,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «الكود / SKU»: الكود فارغ وتم توليد كود ($sku) تلقائياً.',
              severity: ExcelIssueSeverity.warning,
            ),
          );
        }
      }
      final skuKey = sku.toLowerCase();
      final existingSkuProdName = seenSkuToProductName[skuKey];
      if (existingSkuProdName != null) {
        final sameProd =
            _normalizeHeader(existingSkuProdName) == _normalizeHeader(prodName);
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.products,
            sheetName: sheetName,
            rowNumber: rowNum,
            message: sameProd
                ? 'شيت «$sheetName» - صف $rowNum - عمود «الكود / SKU»: الكود ($sku) مكرر لنفس المنتج داخل الملف وتم تخطيه. التوجيه: استخدم كوداً فريداً لكل مقاس/لون أو اتركه فارغاً للتوليد التلقائي.'
                : 'شيت «$sheetName» - صف $rowNum - عمود «الكود / SKU»: الكود ($sku) مستخدم بالفعل للمنتج «$existingSkuProdName» ولا يمكن تكراره للمنتج «$prodName». التوجيه: صحّح الكود ليكون فريداً لكل منتج.',
            severity: ExcelIssueSeverity.warning,
          ),
        );
        continue;
      }
      seenSkuToProductName[skuKey] = prodName;

      final size = _valueAt(row, colMap['size']);
      final color = _valueAt(row, colMap['color']);
      final costVal = _parseDouble(_valueAt(row, colMap['costPrice']));
      final sellVal = cSell != null ? _parseDouble(_valueAt(row, cSell)) : 0.0;
      final wholesaleVal = _parseDouble(
        _valueAt(row, colMap['wholesalePrice']),
      );
      final qtyVal = _parseInt(_valueAt(row, colMap['quantity']));
      final minVal = _parseInt(_valueAt(row, colMap['minStock']), fallback: 5);

      if (costVal < 0 || sellVal < 0 || wholesaleVal < 0 || qtyVal < 0) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.products,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - أعمدة «الأسعار / الكمية»: توجد قيمة سالبة غير مسموح بها. التوجيه: تأكد أن أسعار التكلفة والبيع والجملة والكمية أرقام >= 0.',
          ),
        );
        continue;
      }

      final parsed = MigrationProductRow(
        rowNumber: rowNum,
        productName: prodName,
        categoryName: catName.isEmpty ? 'عام' : catName,
        sku: sku,
        size: size.isEmpty ? 'قياسي' : size,
        color: color.isEmpty ? 'افتراضي' : color,
        costPricePiasters: (costVal * 100).round(),
        sellPricePiasters: (sellVal * 100).round(),
        wholesalePricePiasters: (wholesaleVal * 100).round(),
        quantity: qtyVal,
        minStock: minVal < 0 ? 5 : minVal,
      );

      final existing = variantBySku[skuKey];
      if (existing != null) {
        conflicts.add(
          MigrationProductConflict(
            row: parsed,
            existingVariantId: existing.id,
            existingProductId: existing.productId,
            existingProductName:
                prodNameById[existing.productId] ?? existing.productId,
            existingQty: existing.quantity,
            existingSellPiasters: existing.sellPrice,
          ),
        );
      } else {
        newProducts.add(parsed);
      }
    }
  }

  void _parseCustomersSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required Map<String, Customer> customerByPhone,
    required Set<String> seenPhonesInFile,
    required List<MigrationCustomerRow> newCustomers,
    required List<MigrationCustomerConflict> conflicts,
    required List<ExcelRowIssue> issues,
    bool lenientMode = false,
  }) {
    final cName = colMap['name'];
    final cPhone = colMap['phone'];
    if (cName == null) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.customers,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - عمود «اسم العميل»: العمود غير مربوط. التوجيه: حدد العمود الذي يحتوي على اسم العميل.',
        ),
      );
      return;
    }

    final seenNamesWithoutPhoneInFile = <String>{};
    final existingByNameNoPhone = <String, Customer>{
      for (final c in customerByPhone.values)
        if (!CustomerEntity.isRealPhoneValue(c.phone))
          _normalizeHeader(c.name): c,
    };

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      final name = _valueAt(row, cName);
      var phone = cPhone != null ? _normalizePhone(_valueAt(row, cPhone)) : '';
      if (name.isEmpty) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.customers,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «اسم العميل»: القيمة فارغة. التوجيه: أدخل اسم العميل أو احذف الصف.',
          ),
        );
        continue;
      }

      if (phone.isNotEmpty) {
        if (seenPhonesInFile.contains(phone)) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.customers,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «رقم الهاتف»: الرقم ($phone) مكرر داخل نفس الملف وتم تخطيه. التوجيه: تأكد من عدم تكرار رقم الهاتف لأكثر من عميل.',
              severity: ExcelIssueSeverity.warning,
            ),
          );
          continue;
        }
        seenPhonesInFile.add(phone);
      } else {
        final nameKey = _normalizeHeader(name);
        if (seenNamesWithoutPhoneInFile.contains(nameKey)) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.customers,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «اسم العميل»: العميل ($name) بدون رقم مكرر داخل الملف وتم تخطيه. التوجيه: أضف رقم هاتف لتمييزه أو احذف الصف المكرر.',
              severity: ExcelIssueSeverity.warning,
            ),
          );
          continue;
        }
        seenNamesWithoutPhoneInFile.add(nameKey);
      }

      final rawType = _valueAt(row, colMap['customerType']).toLowerCase();
      final customerType =
          (rawType.contains('جمل') || rawType.contains('wholesale'))
          ? 'wholesale'
          : 'retail';
      final discount = _parseInt(
        _valueAt(row, colMap['discountPercent']),
      ).clamp(0, 100);
      final points = _parseInt(
        _valueAt(row, colMap['loyaltyPoints']),
      ).clamp(0, 100000000);

      final parsed = MigrationCustomerRow(
        rowNumber: rowNum,
        name: name,
        phone: phone,
        customerType: customerType,
        discountPercent: discount,
        loyaltyPoints: points,
      );

      final existing = phone.isNotEmpty
          ? customerByPhone[phone]
          : existingByNameNoPhone[_normalizeHeader(name)];
      if (existing != null) {
        conflicts.add(
          MigrationCustomerConflict(
            row: parsed,
            existingCustomerId: existing.id,
            existingName: existing.name,
          ),
        );
      } else {
        newCustomers.add(parsed);
      }
    }
  }

  void _parseSuppliersSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required Map<String, Supplier> supplierByKey,
    required Set<String> seenSuppliersInFile,
    required List<MigrationSupplierRow> newSuppliers,
    required List<MigrationSupplierConflict> conflicts,
    required List<ExcelRowIssue> issues,
  }) {
    final cName = colMap['name'];
    if (cName == null) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.suppliers,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - عمود «اسم المورد»: العمود غير مربوط. التوجيه: حدد العمود الذي يحتوي على اسم المورد.',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      final name = _valueAt(row, cName);
      if (name.isEmpty) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.suppliers,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «اسم المورد»: القيمة فارغة. التوجيه: أدخل اسم المورد أو احذف الصف.',
          ),
        );
        continue;
      }

      final nameKey = _normalizeHeader(name);
      if (seenSuppliersInFile.contains(nameKey)) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.suppliers,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «اسم المورد»: المورد ($name) مكرر داخل نفس الملف وتم تخطيه. التوجيه: ادمج بيانات المورد في صف واحد.',
            severity: ExcelIssueSeverity.warning,
          ),
        );
        continue;
      }
      seenSuppliersInFile.add(nameKey);

      final phoneRaw = _normalizePhone(_valueAt(row, colMap['phone']));
      final company = _valueAt(row, colMap['companyName']);
      final address = _valueAt(row, colMap['address']);
      final balanceVal = _parseDouble(_valueAt(row, colMap['balance']));

      final parsed = MigrationSupplierRow(
        rowNumber: rowNum,
        name: name,
        phone: phoneRaw.isEmpty ? null : phoneRaw,
        companyName: company.isEmpty ? null : company,
        address: address.isEmpty ? null : address,
        balancePiasters: (balanceVal * 100).round(),
      );

      final existing =
          supplierByKey[nameKey] ??
          (phoneRaw.isNotEmpty ? supplierByKey['phone:$phoneRaw'] : null);
      if (existing != null) {
        conflicts.add(
          MigrationSupplierConflict(
            row: parsed,
            existingSupplierId: existing.id,
            existingName: existing.name,
          ),
        );
      } else {
        newSuppliers.add(parsed);
      }
    }
  }

  void _parseInstallmentsSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required List<MigrationInstallmentRow> newInstallments,
    required List<ExcelRowIssue> issues,
  }) {
    final cContractId = colMap['contractId'];
    final cPhone = colMap['customerPhone'];
    final cCustName = colMap['customerName'];
    final cTotal = colMap['total'];
    final cDuration = colMap['durationMonths'];
    final cRemaining = colMap['remaining'];
    final cPaid = colMap['paidAmount'];

    if ((cPhone == null && cCustName == null) ||
        cTotal == null ||
        cDuration == null ||
        (cRemaining == null && cPaid == null)) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.installments,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - الأعمدة الأساسية: يجب ربط «هاتف العميل» أو «اسم العميل»، مع «إجمالي العقد»، و«عدد الأقساط»، و«المتبقي الحالي» (أو «إجمالي المدفوع»). التوجيه: راجع ربط الأعمدة قبل الفحص.',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      final phone =
          cPhone != null ? _normalizePhone(_valueAt(row, cPhone)) : '';
      final custName =
          cCustName != null ? _valueAt(row, cCustName) : '';
      final totalVal = _parseDouble(_valueAt(row, cTotal));
      final downVal = _parseDouble(_valueAt(row, colMap['downPayment']));
      final interestPct = _parseDouble(
        _valueAt(row, colMap['interestPercent']),
      );
      final duration = _parseInt(_valueAt(row, cDuration));
      final intervalDaysRaw = _valueAt(row, colMap['intervalDays']);
      final intervalDays = intervalDaysRaw.isEmpty
          ? 0
          : _parseInt(intervalDaysRaw, fallback: -1);

      final rawRemainingStr =
          cRemaining != null ? _valueAt(row, cRemaining) : '';
      final rawPaidStr = cPaid != null ? _valueAt(row, cPaid) : '';
      final double remainingVal;
      final bool remainingWasExplicit;
      int? explicitPaidPiasters;
      if (rawRemainingStr.isNotEmpty) {
        remainingVal = _parseDouble(rawRemainingStr);
        remainingWasExplicit = true;
      } else if (cPaid != null && rawPaidStr.isNotEmpty) {
        final paidVal = _parseDouble(rawPaidStr);
        if (paidVal < 0) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.installments,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «إجمالي المدفوع»: القيمة سالبة ($paidVal). التوجيه: أدخل مبلغاً >= 0.',
            ),
          );
          continue;
        }
        explicitPaidPiasters = (paidVal * 100).round();
        remainingVal = (totalVal - paidVal).clamp(0.0, double.infinity);
        remainingWasExplicit = false;
      } else {
        // Blank remaining & paidAmount means unpaid so far (never auto-mark completed).
        remainingVal = totalVal - downVal;
        remainingWasExplicit = false;
      }

      final startDate =
          _parseDate(_valueAt(row, colMap['startDate'])) ?? DateTime.now();
      final statusRaw = _valueAt(row, colMap['status']).toLowerCase();
      final secondaryPhone = _normalizePhone(
        _valueAt(row, colMap['secondaryPhone']),
      );
      final guarantorName = _valueAt(row, colMap['guarantorName']);
      final guarantorPhone = _normalizePhone(
        _valueAt(row, colMap['guarantorPhone']),
      );
      final productDescription = _valueAt(row, colMap['productDescription']);
      final contractNotes = _valueAt(row, colMap['notes']);
      final rawAfterInterest = _valueAt(row, colMap['totalAfterInterest']);
      final int? totalAfterInterestPiasters = rawAfterInterest.isEmpty
          ? null
          : (_parseDouble(rawAfterInterest) * 100).round();
      final DateTime? firstDueDate =
          _parseDate(_valueAt(row, colMap['firstDueDate']));
      final waivedVal = _parseDouble(_valueAt(row, colMap['waivedAmount']));
      final int waivedPiasters =
          waivedVal > 0 ? (waivedVal * 100).round() : 0;

      if (phone.isEmpty && custName.isEmpty) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «هاتف العميل / اسم العميل»: كلاهما فارغ ولا يمكن ربط العقد بأي عميل. التوجيه: أدخل رقم هاتف العميل أو اسمه على الأقل.',
          ),
        );
        continue;
      }
      if (totalVal <= 0 || downVal < 0 || downVal > totalVal) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «إجمالي العقد / المقدم»: القيمة غير صالحة (الإجمالي: $totalVal، المقدم: $downVal). التوجيه: يجب أن يكون الإجمالي > 0 والمقدم >= 0 وألا يتجاوز الإجمالي.',
          ),
        );
        continue;
      }
      final calcTotalPiasters = (totalVal * 100).round();
      final calcDownPiasters = (downVal * 100).round();
      if (totalAfterInterestPiasters != null &&
          totalAfterInterestPiasters >= calcTotalPiasters) {
        final calcPrincipal = calcTotalPiasters - calcDownPiasters;
        final calcInterest = totalAfterInterestPiasters - calcTotalPiasters;
        final calcBp = calcPrincipal > 0
            ? ((calcInterest / calcPrincipal) * 10000).round()
            : 0;
        if (calcBp > 10000) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.installments,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «الإجمالي بالتقسيط»: نسبة التقسيط المحسوبة تتجاوز الحد الأقصى المسموح (100% من أصل التمويل). التوجيه: راجع «أصل المبلغ قبل التقسيط / الكاش» والمقدم و«الإجمالي بالتقسيط».',
            ),
          );
          continue;
        }
      }
      if (duration < 1 || duration > 120) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «عدد الأقساط»: القيمة ($duration) خارج النطاق المسموح. التوجيه: أدخل عدد أقساط بين 1 و 120.',
          ),
        );
        continue;
      }
      if (intervalDays < 0 || intervalDays > 365) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «دورية السداد (أيام)»: القيمة ($intervalDaysRaw) غير صالحة. التوجيه: أدخل 0 للشهري أو عدداً بين 1 و 365 يوم.',
          ),
        );
        continue;
      }
      if (remainingVal < 0) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «المتبقي الحالي»: القيمة الناتجة سالبة ($remainingVal). التوجيه: تأكد أن المبلغ المتبقي >= 0 وأن إجمالي المدفوع لا يتجاوز إجمالي العقد.',
          ),
        );
        continue;
      }
      final interestBp = (interestPct * 100).round();
      if (interestBp < 0 || interestBp > 10000) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «نسبة التقسيط (%)»: النسبة ($interestPct%) غير صالحة. التوجيه: أدخل نسبة بين 0 و 100.',
          ),
        );
        continue;
      }
      if (interestPct > 0 &&
          interestPct < 1 &&
          totalAfterInterestPiasters == null) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installments,
            sheetName: sheetName,
            rowNumber: rowNum,
            severity: ExcelIssueSeverity.warning,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «نسبة التقسيط (%)»: نسبة التقسيط أقل من 1% ($interestPct) — تأكد من كتابتها كرقم عادي مثل 20 وليس بتنسيق % في الإكسيل.',
          ),
        );
      }
      if (interestPct > 0 && totalAfterInterestPiasters != null) {
        final calcPrincipal = calcTotalPiasters - calcDownPiasters;
        final expectedAfterInterest = calcTotalPiasters +
            ((calcPrincipal * interestBp) / 10000).round();
        if ((totalAfterInterestPiasters - expectedAfterInterest).abs() > 100) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.installments,
              sheetName: sheetName,
              rowNumber: rowNum,
              severity: ExcelIssueSeverity.warning,
              message:
                  'شيت «$sheetName» - صف $rowNum: تم إدخال كلٍ من نسبة التقسيط والإجمالي بالتقسيط بقيمتين مختلفتين — سيتم اعتماد (الإجمالي بالتقسيط) وحساب النسبة منه تلقائياً.',
            ),
          );
        }
      }

      final remainingPiasters = (remainingVal * 100).round();
      String status = 'active';
      if (remainingPiasters == 0 ||
          statusRaw.contains('مكتمل') ||
          statusRaw.contains('complete')) {
        status = 'completed';
      } else if (statusRaw.contains('ملغ') || statusRaw.contains('cancel')) {
        status = 'cancelled';
      } else if (statusRaw.contains('متأخر') || statusRaw.contains('overdue')) {
        status = 'overdue';
      }

      newInstallments.add(
        MigrationInstallmentRow(
          rowNumber: rowNum,
          contractId: cContractId != null
              ? _valueAt(row, cContractId).trim().isEmpty
                  ? null
                  : _valueAt(row, cContractId).trim()
              : null,
          customerPhone: phone,
          customerName: custName.isEmpty ? 'عميل $phone' : custName,
          totalPiasters: (totalVal * 100).round(),
          downPaymentPiasters: (downVal * 100).round(),
          interestBp: interestBp,
          durationMonths: duration,
          intervalDays: intervalDays,
          remainingPiasters: remainingPiasters,
          remainingWasExplicit: remainingWasExplicit,
          paidPiasters: explicitPaidPiasters,
          totalAfterInterestPiasters: totalAfterInterestPiasters,
          firstDueDate: firstDueDate,
          waivedPiasters: waivedPiasters,
          startDate: startDate,
          status: status,
          secondaryPhone: secondaryPhone.isEmpty ? null : secondaryPhone,
          guarantorName: guarantorName.isEmpty ? null : guarantorName,
          guarantorPhone: guarantorPhone.isEmpty ? null : guarantorPhone,
          productDescription:
              productDescription.isEmpty ? null : productDescription,
          notes: contractNotes.isEmpty ? null : contractNotes,
        ),
      );
    }
  }

  void _parseInstallmentPaymentsSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required List<MigrationInstallmentPaymentRow> newInstallmentPayments,
    required List<ExcelRowIssue> issues,
  }) {
    final cContractId = colMap['contractId'];
    final cPaidAt = colMap['paidAt'];
    final cAmount = colMap['amount'];
    if (cContractId == null || cPaidAt == null || cAmount == null) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.installmentPayments,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - يجب ربط «رقم العقد»، «تاريخ الدفع» و«المبلغ».',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final contractId = _valueAt(row, cContractId).trim();
      final paidAt = _parseDate(_valueAt(row, cPaidAt));
      final amount = _parseDouble(_valueAt(row, cAmount));
      if (contractId.isEmpty || paidAt == null || amount <= 0) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.installmentPayments,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'صف دفعة غير صالح: رقم العقد وتاريخ الدفع والمبلغ المطلوبة.',
          ),
        );
        continue;
      }

      final methodRaw = colMap['paymentMethod'] == null
          ? ''
          : _valueAt(row, colMap['paymentMethod']).toLowerCase();
      final paymentMethod = methodRaw.contains('card') ||
              methodRaw.contains('فيزا') ||
              methodRaw.contains('بطاقة')
          ? 'card'
          : 'cash';
      final receiptNumber = colMap['receiptNumber'] == null
          ? null
          : _valueAt(row, colMap['receiptNumber']).trim();
      final rawNotes = colMap['notes'] == null
          ? null
          : _valueAt(row, colMap['notes']).trim();
      final excessDestination = colMap['excessDestination'] == null
          ? ''
          : _valueAt(row, colMap['excessDestination']).trim().toLowerCase();
      final isExcessToNext =
          excessDestination == 'التالي' ||
          excessDestination == 'القسط التالي' ||
          excessDestination == 'next';
      var notes = rawNotes ?? '';
      if (isExcessToNext && !notes.contains('[EXCESS_TO_NEXT]')) {
        notes = notes.isEmpty ? '[EXCESS_TO_NEXT]' : '$notes [EXCESS_TO_NEXT]';
      }
      final customerName = colMap['customerName'] == null
          ? ''
          : _valueAt(row, colMap['customerName']).trim();

      newInstallmentPayments.add(
        MigrationInstallmentPaymentRow(
          rowNumber: rowNum,
          contractId: contractId,
          customerName: customerName,
          paidAt: paidAt,
          amountPiasters: (amount * 100).round(),
          paymentMethod: paymentMethod,
          receiptNumber: receiptNumber?.isEmpty == true ? null : receiptNumber,
          notes: notes.isEmpty ? null : notes,
        ),
      );
    }
  }

  void _parseExpensesSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required List<MigrationExpenseRow> newExpenses,
    required List<ExcelRowIssue> issues,
    bool lenientMode = false,
  }) {
    final cCat = colMap['category'];
    final cAmount = colMap['amount'];
    if (cAmount == null || (cCat == null && !lenientMode)) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.expenses,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - الأعمدة الأساسية: يجب تحديد عمودي «بند المصروف» و«المبلغ». التوجيه: اربط العمودين من قائمة الربط.',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      var category = cCat != null ? _valueAt(row, cCat) : '';
      if (category.isEmpty) {
        if (lenientMode) {
          category = 'مصروفات عامة';
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.expenses,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «بند المصروف»: القيمة فارغة وتم تعيين «مصروفات عامة» تلقائياً.',
              severity: ExcelIssueSeverity.warning,
            ),
          );
        } else {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.expenses,
              sheetName: sheetName,
              rowNumber: rowNum,
              message:
                  'شيت «$sheetName» - صف $rowNum - عمود «بند المصروف»: القيمة فارغة. التوجيه: أدخل بند المصروف أو فعّل الوضع المرن.',
            ),
          );
          continue;
        }
      }

      final amountVal = _parseDouble(_valueAt(row, cAmount));
      if (amountVal <= 0) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.expenses,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «المبلغ»: القيمة ($amountVal) غير صالحة. التوجيه: أدخل مبلغاً أكبر من صفر.',
          ),
        );
        continue;
      }

      final parsedDate = _parseDate(_valueAt(row, colMap['expenseDate']));
      if (parsedDate == null && lenientMode) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.expenses,
            sheetName: sheetName,
            rowNumber: rowNum,
            message: 'تاريخ المصروف غير محدد — تم استخدام تاريخ اليوم.',
            severity: ExcelIssueSeverity.warning,
          ),
        );
      }
      final notes = _valueAt(row, colMap['notes']);

      newExpenses.add(
        MigrationExpenseRow(
          rowNumber: rowNum,
          category: category,
          amountPiasters: (amountVal * 100).round(),
          expenseDate: parsedDate ?? DateTime.now(),
          notes: notes.isEmpty ? null : notes,
        ),
      );
    }
  }

  void _parseHistoricalSalesSheet({
    required List<List<String>> rows,
    required String sheetName,
    required Map<String, int?> colMap,
    int headerRowIndex = 0,
    required List<MigrationHistoricalSaleRow> newSales,
    required List<ExcelRowIssue> issues,
    bool lenientMode = false,
  }) {
    final cTotal = colMap['total'];
    if (cTotal == null) {
      issues.add(
        ExcelRowIssue(
          entity: ExcelImportEntity.historicalSales,
          sheetName: sheetName,
          rowNumber: headerRowIndex + 1,
          message:
              'شيت «$sheetName» - صف ${headerRowIndex + 1} - عمود «إجمالي الفاتورة»: العمود غير مربوط. التوجيه: اختر العمود الذي يحتوي على إجمالي الفاتورة.',
        ),
      );
      return;
    }

    for (var r = headerRowIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;

      final totalVal = _parseDouble(_valueAt(row, cTotal));
      if (totalVal <= 0) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.historicalSales,
            sheetName: sheetName,
            rowNumber: rowNum,
            message:
                'شيت «$sheetName» - صف $rowNum - عمود «إجمالي الفاتورة»: القيمة ($totalVal) غير صالحة. التوجيه: أدخل إجمالياً أكبر من صفر.',
          ),
        );
        continue;
      }

      var shortRef = _valueAt(row, colMap['shortRef']);
      if (shortRef.isEmpty) {
        shortRef = 'HIST-${_uuid.v4().substring(0, 6).toUpperCase()}';
        if (lenientMode) {
          issues.add(
            ExcelRowIssue(
              entity: ExcelImportEntity.historicalSales,
              sheetName: sheetName,
              rowNumber: rowNum,
              message: 'تم توليد رقم فاتورة مرجعي ($shortRef) تلقائياً.',
              severity: ExcelIssueSeverity.warning,
            ),
          );
        }
      }

      final payRaw = _valueAt(row, colMap['paymentMethod']).toLowerCase();
      final paymentMethod =
          (payRaw.contains('card') ||
              payRaw.contains('فيزا') ||
              payRaw.contains('بطاقة'))
          ? 'card'
          : 'cash';

      final parsedDate = _parseDate(_valueAt(row, colMap['date']));
      if (parsedDate == null && lenientMode) {
        issues.add(
          ExcelRowIssue(
            entity: ExcelImportEntity.historicalSales,
            sheetName: sheetName,
            rowNumber: rowNum,
            message: 'تاريخ الفاتورة مفقود — تم استخدام تاريخ اليوم.',
            severity: ExcelIssueSeverity.warning,
          ),
        );
      }
      final custName = _valueAt(row, colMap['customerName']);

      newSales.add(
        MigrationHistoricalSaleRow(
          rowNumber: rowNum,
          shortRef: shortRef,
          totalPiasters: (totalVal * 100).round(),
          paymentMethod: paymentMethod,
          date: parsedDate ?? DateTime.now(),
          customerName: custName.isEmpty ? null : custName,
        ),
      );
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 6. ATOMIC TRANSACTIONAL COMMIT
  // ═══════════════════════════════════════════════════════════════════════════

  /// Commits a reviewed [WorkbookImportPreview] inside a single SQLite
  /// transaction preserving all foreign keys, CHECK constraints, and audit logs.
  Future<WorkbookImportResult> executeWorkbookImport({
    required WorkbookImportPreview preview,
    required String userId,
    String? defaultActivityType,
  }) async {
    final branchId = await _branchProvider.getBranchId();
    final now = DateTime.now();
    final resolvedActivityType = await _resolveDefaultActivityType(
      defaultActivityType,
    );

    int productsAdded = 0;
    int productsUpdated = 0;
    int productsSkipped = 0;
    int customersAdded = 0;
    int customersUpdated = 0;
    int customersSkipped = 0;
    int suppliersAdded = 0;
    int suppliersUpdated = 0;
    int suppliersSkipped = 0;
    int installmentsAdded = 0;
    int installmentPaymentsAdded = 0;
    final newContractIdByOldContractId = <String, String>{};

    await _db.transaction(() async {
      // ── 1. Categories & Products Cache ───────────────────────────────────
      final existingCats = await (_db.select(
        _db.categories,
      )..where((c) => c.deletedAt.isNull())).get();
      final catByName = {
        for (final c in existingCats) c.name.trim().toLowerCase(): c.id,
      };

      final existingProds = await (_db.select(
        _db.products,
      )..where((p) => p.deletedAt.isNull())).get();
      final prodByKey = {
        for (final p in existingProds)
          '${p.name.trim().toLowerCase()}||${p.categoryId}': p.id,
      };

      Future<String> getOrCreateCategory(String name) async {
        final key = name.trim().toLowerCase();
        final cached = catByName[key];
        if (cached != null) return cached;
        final id = _uuid.v4();
        await _db
            .into(_db.categories)
            .insert(
              CategoriesCompanion.insert(
                id: id,
                branchId: branchId,
                name: name.trim(),
                createdAt: now,
                updatedAt: now,
              ),
            );
        catByName[key] = id;
        return id;
      }

      Future<String> getOrCreateProduct(
        String name,
        String categoryId,
        int minStock,
      ) async {
        final key = '${name.trim().toLowerCase()}||$categoryId';
        final cached = prodByKey[key];
        if (cached != null) return cached;
        final id = _uuid.v4();
        await _db
            .into(_db.products)
            .insert(
              ProductsCompanion.insert(
                id: id,
                branchId: branchId,
                name: name.trim(),
                categoryId: categoryId,
                activityType: drift.Value(resolvedActivityType),
                minStock: drift.Value(minStock),
                createdAt: now,
                updatedAt: now,
              ),
            );
        prodByKey[key] = id;
        return id;
      }

      // ── 2. Insert New Products & Variants ────────────────────────────────
      for (final row in preview.newProducts) {
        final catId = await getOrCreateCategory(row.categoryName);
        final prodId = await getOrCreateProduct(
          row.productName,
          catId,
          row.minStock,
        );
        final variantId = _uuid.v4();

        await _db
            .into(_db.productVariants)
            .insert(
              ProductVariantsCompanion.insert(
                id: variantId,
                branchId: branchId,
                productId: prodId,
                sku: row.sku,
                color: row.color,
                size: row.size,
                quantity: drift.Value(row.quantity),
                costPrice: row.costPricePiasters,
                sellPrice: row.sellPricePiasters,
                wholesalePrice: drift.Value(row.wholesalePricePiasters),
                createdAt: now,
                updatedAt: now,
              ),
            );

        if (row.quantity > 0) {
          await _db
              .into(_db.inventoryLogs)
              .insert(
                InventoryLogsCompanion.insert(
                  id: _uuid.v4(),
                  branchId: branchId,
                  variantId: variantId,
                  type: 'in',
                  qtyDelta: row.quantity,
                  refType: 'excel_migration',
                  reason: const drift.Value('استيراد ونقل بيانات من إكسيل'),
                  userId: userId,
                  createdAt: now,
                ),
              );
        }
        productsAdded++;
      }

      // ── 3. Resolve Product Conflicts ─────────────────────────────────────
      for (final c in preview.productConflicts) {
        if (c.action == ExcelConflictAction.skip) {
          productsSkipped++;
          continue;
        }
        final newQty = c.action == ExcelConflictAction.addQuantity
            ? c.existingQty + c.row.quantity
            : c.row.quantity;
        final delta = newQty - c.existingQty;

        await (_db.update(
          _db.productVariants,
        )..where((v) => v.id.equals(c.existingVariantId))).write(
          ProductVariantsCompanion(
            costPrice: drift.Value(c.row.costPricePiasters),
            sellPrice: drift.Value(c.row.sellPricePiasters),
            wholesalePrice: drift.Value(c.row.wholesalePricePiasters),
            quantity: drift.Value(newQty),
            updatedAt: drift.Value(now),
          ),
        );

        if (delta != 0) {
          await _db
              .into(_db.inventoryLogs)
              .insert(
                InventoryLogsCompanion.insert(
                  id: _uuid.v4(),
                  branchId: branchId,
                  variantId: c.existingVariantId,
                  type: delta > 0 ? 'in' : 'out',
                  qtyDelta: delta,
                  refType: 'excel_migration_update',
                  reason: const drift.Value('تحديث مخزون من استيراد إكسيل'),
                  userId: userId,
                  createdAt: now,
                ),
              );
        }
        productsUpdated++;
      }

      // ── 4. Customers (New + Conflicts) ───────────────────────────────────
      final existingCustomers = await _db.select(_db.customers).get();
      final customerIdByPhone = {
        for (final c in existingCustomers) _normalizePhone(c.phone): c.id,
      };

      for (final row in preview.newCustomers) {
        // Guard against soft-deleted row with same UNIQUE phone
        final existingAny =
            row.phone.isNotEmpty ? customerIdByPhone[row.phone] : null;
        if (existingAny != null) {
          await (_db.update(
            _db.customers,
          )..where((c) => c.id.equals(existingAny))).write(
            CustomersCompanion(
              name: drift.Value(row.name),
              customerType: drift.Value(row.customerType),
              discountPercent: drift.Value(row.discountPercent),
              loyaltyPoints: drift.Value(row.loyaltyPoints),
              deletedAt: const drift.Value(null),
              updatedAt: drift.Value(now),
            ),
          );
          customersUpdated++;
          continue;
        }

        final id = _uuid.v4();
        final storedPhone =
            row.phone.trim().isEmpty ? '__NO_PHONE__$id' : row.phone.trim();
        await _db
            .into(_db.customers)
            .insert(
              CustomersCompanion.insert(
                id: id,
                branchId: branchId,
                name: row.name,
                phone: storedPhone,
                customerType: drift.Value(row.customerType),
                discountPercent: drift.Value(row.discountPercent),
                loyaltyPoints: drift.Value(row.loyaltyPoints),
                createdAt: now,
                updatedAt: now,
              ),
            );
        customerIdByPhone[storedPhone] = id;
        customersAdded++;
      }

      for (final c in preview.customerConflicts) {
        if (c.action == ExcelConflictAction.skip) {
          customersSkipped++;
          continue;
        }
        await (_db.update(
          _db.customers,
        )..where((t) => t.id.equals(c.existingCustomerId))).write(
          CustomersCompanion(
            name: drift.Value(c.row.name),
            customerType: drift.Value(c.row.customerType),
            discountPercent: drift.Value(c.row.discountPercent),
            loyaltyPoints: drift.Value(c.row.loyaltyPoints),
            updatedAt: drift.Value(now),
          ),
        );
        customersUpdated++;
      }

      // ── 5. Suppliers (New + Conflicts) ───────────────────────────────────
      for (final row in preview.newSuppliers) {
        await _db
            .into(_db.suppliers)
            .insert(
              SuppliersCompanion.insert(
                id: _uuid.v4(),
                branchId: branchId,
                name: row.name,
                phone: drift.Value(row.phone),
                companyName: drift.Value(row.companyName),
                address: drift.Value(row.address),
                balance: drift.Value(row.balancePiasters),
                createdAt: now,
                updatedAt: now,
              ),
            );
        suppliersAdded++;
      }

      for (final c in preview.supplierConflicts) {
        if (c.action == ExcelConflictAction.skip) {
          suppliersSkipped++;
          continue;
        }
        await (_db.update(
          _db.suppliers,
        )..where((t) => t.id.equals(c.existingSupplierId))).write(
          SuppliersCompanion(
            phone: drift.Value(c.row.phone),
            companyName: drift.Value(c.row.companyName),
            address: drift.Value(c.row.address),
            balance: drift.Value(c.row.balancePiasters),
            updatedAt: drift.Value(now),
          ),
        );
        suppliersUpdated++;
      }

      // ── 6. Open Installment Contracts (No Phantom Cash Movements) ────────
      final customerIdByName = <String, String>{};
      if (preview.newInstallments.any((r) => r.customerPhone.isEmpty)) {
        final allCusts = await (_db.select(
          _db.customers,
        )..where((c) => c.deletedAt.isNull())).get();
        for (final c in allCusts) {
          customerIdByName[_normalizeHeader(c.name)] = c.id;
        }
      }

      final autoSettings = await _loadInstallmentAutomationSettings();
      final newInstallmentNotesMeta = <String, Map<String, dynamic>>{};
      final financedTotalByContractId = <String, int>{};

      final existingContractIdsReused = <String>{};
      for (final row in preview.newInstallments) {
        String? customerId;
        if (row.customerPhone.isNotEmpty) {
          customerId = customerIdByPhone[row.customerPhone];
          if (customerId == null) {
            customerId = _uuid.v4();
            await _db
                .into(_db.customers)
                .insert(
                  CustomersCompanion.insert(
                    id: customerId,
                    branchId: branchId,
                    name: row.customerName,
                    phone: row.customerPhone,
                    createdAt: now,
                    updatedAt: now,
                  ),
                );
            customerIdByPhone[row.customerPhone] = customerId;
            customerIdByName[_normalizeHeader(row.customerName)] = customerId;
            customersAdded++;
          }
        } else {
          final nameKey = _normalizeHeader(row.customerName);
          customerId = customerIdByName[nameKey];
          if (customerId == null) {
            customerId = _uuid.v4();
            await _db
                .into(_db.customers)
                .insert(
                  CustomersCompanion.insert(
                    id: customerId,
                    branchId: branchId,
                    name: row.customerName,
                    phone: '${CustomerEntity.noPhonePrefix}$customerId',
                    createdAt: now,
                    updatedAt: now,
                  ),
                );
            customerIdByName[nameKey] = customerId;
            customersAdded++;
          }
        }

        if (row.contractId != null && row.contractId!.isNotEmpty) {
          final existingByRef = await (_db.select(_db.customerInstallments)
                ..where((t) =>
                    t.deletedAt.isNull() &
                    (t.id.equals(row.contractId!) |
                        t.saleId.equals(row.contractId!))))
              .getSingleOrNull();
          String? existingId = existingByRef?.id;
          if (existingId == null) {
            final metaRow = await (_db.select(_db.appMeta)
                  ..where((t) => t.key.equals('installment_promissory_notes')))
                .getSingleOrNull();
            if (metaRow != null && metaRow.value.isNotEmpty) {
              try {
                final decoded = jsonDecode(metaRow.value);
                if (decoded is Map) {
                  for (final entry in decoded.entries) {
                    if (entry.value is Map &&
                        (entry.value as Map)['migratedContractId'] ==
                            row.contractId) {
                      existingId = entry.key.toString();
                      break;
                    }
                  }
                }
              } catch (_) {}
            }
          }
          if (existingId != null) {
            newContractIdByOldContractId[row.contractId!] = existingId;
            existingContractIdsReused.add(existingId);
            continue;
          }
        }

        final principal = row.principalPiasters;
        final int interestAmount;
        final int effectiveInterestBp;
        if (row.totalAfterInterestPiasters != null &&
            row.totalAfterInterestPiasters! >= row.totalPiasters) {
          interestAmount = row.totalAfterInterestPiasters! - row.totalPiasters;
          effectiveInterestBp = principal > 0
              ? ((interestAmount / principal) * 10000).round()
              : 0;
        } else {
          interestAmount = (principal * row.interestBp / 10000).round();
          effectiveInterestBp = row.interestBp;
        }
        final financedTotal = principal + interestAmount;
        final monthlyAmount = (financedTotal / row.durationMonths).round();
        final endDate = row.firstDueDate != null
            ? InstallmentCalculator.addInstallmentInterval(
                row.firstDueDate!,
                row.durationMonths - 1,
                intervalDays: row.intervalDays,
              )
            : InstallmentCalculator.addInstallmentInterval(
                row.startDate,
                row.durationMonths,
                intervalDays: row.intervalDays,
              );
        final contractId = _uuid.v4();
        financedTotalByContractId[contractId] = financedTotal;
        if (row.contractId != null && row.contractId!.isNotEmpty) {
          newContractIdByOldContractId[row.contractId!] = contractId;
        }

        final regularPaymentsForContract = row.contractId == null
            ? 0
            : preview.newInstallmentPayments
                .where((payment) =>
                    payment.contractId == row.contractId &&
                    payment.receiptNumber != 'DOWN_PAYMENT' &&
                    payment.receiptNumber != 'INTEREST_WAIVER' &&
                    payment.paymentMethod != 'waiver')
                .fold<int>(0, (sum, payment) => sum + payment.amountPiasters);
        var importedRemaining = row.remainingPiasters;
        if (!row.remainingWasExplicit) {
          final explicitPaid = row.paidPiasters ?? 0;
          final effectivePaid = explicitPaid > regularPaymentsForContract
              ? explicitPaid
              : regularPaymentsForContract;
          importedRemaining = ((financedTotal - effectivePaid - row.waivedPiasters)
                  .clamp(0, financedTotal))
              .toInt();
        }

        await _db
            .into(_db.customerInstallments)
            .insert(
              CustomerInstallmentsCompanion.insert(
                id: contractId,
                branchId: branchId,
                saleId:
                    row.referenceCode ??
                    'MIGRATED_EXCEL_${contractId.substring(0, 8).toUpperCase()}',
                customerId: customerId,
                totalPiasters: row.totalPiasters,
                downPaymentPiasters: drift.Value(row.downPaymentPiasters),
                principalPiasters: principal,
                interestBp: effectiveInterestBp,
                monthlyAmountPiasters: monthlyAmount,
                remainingPiasters: importedRemaining,
                durationMonths: row.durationMonths,
                startDate: row.startDate,
                endDate: endDate,
                status: drift.Value(
                  importedRemaining == 0 ? 'completed' : row.status,
                ),
                createdBy: userId,
                createdAt: now,
                updatedAt: now,
              ),
            );

        if (row.intervalDays > 0 ||
            row.secondaryPhone != null ||
            row.guarantorName != null ||
            row.guarantorPhone != null ||
            row.productDescription != null ||
            row.notes != null ||
            row.firstDueDate != null ||
            (row.contractId != null && row.contractId!.isNotEmpty)) {
          newInstallmentNotesMeta[contractId] = {
            if (row.contractId != null && row.contractId!.isNotEmpty)
              'migratedContractId': row.contractId,
            if (row.intervalDays > 0) 'intervalDays': row.intervalDays,
            if (row.secondaryPhone != null)
              'secondaryPhone': row.secondaryPhone,
            if (row.guarantorName != null) 'guarantorName': row.guarantorName,
            if (row.guarantorPhone != null)
              'guarantorPhone': row.guarantorPhone,
            if (row.productDescription != null)
              'productDescription': row.productDescription,
            if (row.notes != null) 'contractNotes': row.notes,
            if (row.firstDueDate != null)
              'firstDueDate': row.firstDueDate!.toIso8601String(),
          };
        }

        if (row.waivedPiasters > 0) {
          await _db.into(_db.installmentPayments).insert(
                InstallmentPaymentsCompanion.insert(
                  id: _uuid.v4(),
                  branchId: branchId,
                  customerInstallmentId: contractId,
                  amountPiasters: row.waivedPiasters,
                  paymentMethod: 'cash',
                  paidAt: row.startDate,
                  receiptNumber: const drift.Value('INTEREST_WAIVER'),
                  notes: const drift.Value('خصم سماح / جبر مبلغ عند الترحيل'),
                  recordedBy: userId,
                  createdAt: now,
                  updatedAt: now,
                ),
              );
          installmentPaymentsAdded++;
        }

        // Split any prior paid amount not already covered by imported payment rows
        // into chronological per-installment OPENING_PAID entries so
        // allocatePaymentsToSchedule marks the earliest installments paid.
        final priorPaidGap = financedTotal -
            importedRemaining -
            regularPaymentsForContract -
            row.waivedPiasters;
        if (priorPaidGap > 0) {
          var remainingPrior = priorPaidGap;
          final schedRes = InstallmentCalculator.calculateSchedule(
            principalPiasters: row.totalPiasters,
            durationMonths: row.durationMonths,
            interestModel: InstallmentInterestModel.fixed,
            interestValue: interestAmount,
            downPaymentPiasters: row.downPaymentPiasters,
            startDate: row.startDate,
            intervalDays: row.intervalDays,
            firstDueDate: row.firstDueDate,
          );
          final schedule = schedRes.getOrElse(() => const []);
          if (schedule.isEmpty) {
            await _db.into(_db.installmentPayments).insert(
                  InstallmentPaymentsCompanion.insert(
                    id: _uuid.v4(),
                    branchId: branchId,
                    customerInstallmentId: contractId,
                    amountPiasters: remainingPrior,
                    paymentMethod: 'cash',
                    paidAt: row.startDate,
                    receiptNumber: const drift.Value('OPENING_PAID'),
                    notes: const drift.Value('دفعة سابقة مسددة قبل الترحيل'),
                    recordedBy: userId,
                    createdAt: now,
                    updatedAt: now,
                  ),
                );
            installmentPaymentsAdded++;
          } else {
            InstallmentScheduleEntry? partialOpeningEntry;
            var partialOpeningPaid = 0;
            DateTime? nextDueAfterPartial;
            for (var idx = 0;
                idx < schedule.length && remainingPrior > 0;
                idx++) {
              final entry = schedule[idx];
              final payAmt = remainingPrior >= entry.amountPiasters
                  ? entry.amountPiasters
                  : remainingPrior;
              remainingPrior -= payAmt;
              if (payAmt > 0 && payAmt < entry.amountPiasters) {
                partialOpeningEntry = entry;
                partialOpeningPaid = payAmt;
                nextDueAfterPartial =
                    idx + 1 < schedule.length ? schedule[idx + 1].dueDate : null;
              }
              await _db.into(_db.installmentPayments).insert(
                    InstallmentPaymentsCompanion.insert(
                      id: _uuid.v4(),
                      branchId: branchId,
                      customerInstallmentId: contractId,
                      amountPiasters: payAmt,
                      paymentMethod: 'cash',
                      paidAt: entry.dueDate,
                      receiptNumber: const drift.Value('OPENING_PAID'),
                      notes: drift.Value(
                        'سداد سابق قبل الترحيل (قسط رقم ${entry.installmentNumber})',
                      ),
                      recordedBy: userId,
                      createdAt: now,
                      updatedAt: now,
                    ),
                  );
              installmentPaymentsAdded++;
            }
            if (remainingPrior > 0) {
              await _db.into(_db.installmentPayments).insert(
                    InstallmentPaymentsCompanion.insert(
                      id: _uuid.v4(),
                      branchId: branchId,
                      customerInstallmentId: contractId,
                      amountPiasters: remainingPrior,
                      paymentMethod: 'cash',
                      paidAt: row.startDate,
                      receiptNumber: const drift.Value('OPENING_PAID'),
                      notes: const drift.Value('دفعة سابقة مسددة قبل الترحيل'),
                      recordedBy: userId,
                      createdAt: now,
                      updatedAt: now,
                    ),
                  );
              installmentPaymentsAdded++;
            } else if (partialOpeningEntry != null &&
                regularPaymentsForContract == 0) {
              _recordMergeDeferralIfEligible(
                contractId: contractId,
                autoSettings: autoSettings,
                newInstallmentNotesMeta: newInstallmentNotesMeta,
                existingMetaSnapshot: const <String, dynamic>{},
                targetInstallmentNumber:
                    partialOpeningEntry.installmentNumber,
                remainder:
                    partialOpeningEntry.amountPiasters - partialOpeningPaid,
                paidBeforeDeferral: partialOpeningPaid,
                originalDueDate: partialOpeningEntry.dueDate,
                nextPendingDueDate: nextDueAfterPartial,
                lastScheduleDue: schedule.last.dueDate,
                now: now,
              );
            }
          }
        }
        installmentsAdded++;
      }

      final existingMetaSnapshot =
          (autoSettings.excessBehavior == InstallmentExcessBehavior.next ||
                  autoSettings.underpaymentBehavior !=
                      InstallmentUnderpaymentBehavior.keepOpen)
              ? await _loadInstallmentNotesMeta()
              : const <String, dynamic>{};

      final existingContractPaymentDelta = <String, int>{};
      final existingPaysForImport = await (_db.select(_db.installmentPayments)
            ..where((t) => t.deletedAt.isNull()))
          .get();
      final sigCountsByContract = <String, Map<String, int>>{};
      final receiptCountsByContract = <String, Map<String, int>>{};
      for (final p in existingPaysForImport) {
        final sig = _paymentSignatureKey(
          p.paidAt,
          p.amountPiasters,
          p.paymentMethod,
        );
        final sigMap =
            sigCountsByContract.putIfAbsent(p.customerInstallmentId, () => {});
        sigMap[sig] = (sigMap[sig] ?? 0) + 1;
        final rec = p.receiptNumber?.trim() ?? '';
        if (rec.isNotEmpty) {
          final recMap = receiptCountsByContract.putIfAbsent(
            p.customerInstallmentId,
            () => {},
          );
          recMap[rec] = (recMap[rec] ?? 0) + 1;
        }
      }

      final uninsertedNewCashByContract = <String, int>{};
      for (final p in preview.newInstallmentPayments) {
        final cid = newContractIdByOldContractId[p.contractId];
        if (cid == null || existingContractIdsReused.contains(cid)) continue;
        if (p.receiptNumber == 'DOWN_PAYMENT' ||
            p.receiptNumber == 'INTEREST_WAIVER' ||
            p.paymentMethod == 'waiver') {
          continue;
        }
        uninsertedNewCashByContract[cid] =
            (uninsertedNewCashByContract[cid] ?? 0) + p.amountPiasters;
      }

      for (final payment in preview.newInstallmentPayments) {
        var newContractId = newContractIdByOldContractId[payment.contractId];
        var isExistingContract =
            newContractId != null &&
            existingContractIdsReused.contains(newContractId);
        if (newContractId == null) {
          final existingContract = await (_db.select(_db.customerInstallments)
                ..where(
                  (t) =>
                      (t.id.equals(payment.contractId) |
                          t.saleId.equals(payment.contractId)) &
                      t.deletedAt.isNull(),
                ))
              .getSingleOrNull();
          newContractId = existingContract?.id;
          if (newContractId == null) {
            for (final entry in existingMetaSnapshot.entries) {
              if (entry.value is Map &&
                  (entry.value as Map)['migratedContractId'] ==
                      payment.contractId) {
                newContractId = entry.key;
                break;
              }
            }
          }
          isExistingContract = newContractId != null;
        }
        if (newContractId == null) continue;
        if (isExistingContract &&
            _consumeMatchingPayment(
              contractId: newContractId,
              paidAt: payment.paidAt,
              amountPiasters: payment.amountPiasters,
              paymentMethod: payment.paymentMethod,
              receiptNumber: payment.receiptNumber,
              sigCountsByContract: sigCountsByContract,
              receiptCountsByContract: receiptCountsByContract,
            )) {
          continue;
        }
        await _applyAutomationAroundPayment(
          contractId: newContractId,
          uninsertedCashPiasters: isExistingContract
              ? 0
              : (uninsertedNewCashByContract[newContractId] ?? 0),
          pendingContractDelta: isExistingContract
              ? (existingContractPaymentDelta[newContractId] ?? 0)
              : 0,
          financedTotalOverride: financedTotalByContractId[newContractId],
          paymentAmountPiasters: payment.amountPiasters,
          rawNotes: payment.notes,
          paymentMethod: payment.paymentMethod,
          receiptNumber: payment.receiptNumber,
          autoSettings: autoSettings,
          newInstallmentNotesMeta: newInstallmentNotesMeta,
          existingMetaSnapshot: existingMetaSnapshot,
          now: now,
          writePaymentFn: (effectiveNotes) =>
              _db.into(_db.installmentPayments).insert(
                    InstallmentPaymentsCompanion.insert(
                      id: _uuid.v4(),
                      branchId: branchId,
                      customerInstallmentId: newContractId!,
                      amountPiasters: payment.amountPiasters,
                      paymentMethod: payment.paymentMethod,
                      paidAt: payment.paidAt,
                      receiptNumber: drift.Value(payment.receiptNumber),
                      notes: drift.Value(effectiveNotes),
                      recordedBy: userId,
                      createdAt: now,
                      updatedAt: now,
                    ),
                  ),
        );
        installmentPaymentsAdded++;
        final isCashPayment =
            payment.receiptNumber != 'DOWN_PAYMENT' &&
            payment.receiptNumber != 'INTEREST_WAIVER' &&
            payment.paymentMethod != 'waiver';
        if (!isExistingContract && isCashPayment) {
          final currentUninserted =
              uninsertedNewCashByContract[newContractId] ?? 0;
          final nextUninserted = currentUninserted - payment.amountPiasters;
          uninsertedNewCashByContract[newContractId] =
              nextUninserted > 0 ? nextUninserted : 0;
        }
        if (isExistingContract && isCashPayment) {
          existingContractPaymentDelta[newContractId] =
              (existingContractPaymentDelta[newContractId] ?? 0) +
              payment.amountPiasters;
        }
      }

      for (final conflict in preview.installmentPaymentConflicts) {
        if (conflict.action != ExcelConflictAction.update) continue;
        await _applyAutomationAroundPayment(
          contractId: conflict.existingContractId,
          excludePaymentId: conflict.existingPaymentId,
          pendingContractDelta:
              existingContractPaymentDelta[conflict.existingContractId] ?? 0,
          paymentAmountPiasters: conflict.row.amountPiasters,
          rawNotes: conflict.row.notes,
          paymentMethod: conflict.row.paymentMethod,
          receiptNumber: conflict.row.receiptNumber,
          autoSettings: autoSettings,
          newInstallmentNotesMeta: newInstallmentNotesMeta,
          existingMetaSnapshot: existingMetaSnapshot,
          now: now,
          writePaymentFn: (effectiveNotes) => (_db.update(_db.installmentPayments)
                ..where((t) => t.id.equals(conflict.existingPaymentId)))
              .write(
            InstallmentPaymentsCompanion(
              amountPiasters: drift.Value(conflict.row.amountPiasters),
              paymentMethod: drift.Value(conflict.row.paymentMethod),
              paidAt: drift.Value(conflict.row.paidAt),
              receiptNumber: drift.Value(conflict.row.receiptNumber),
              notes: drift.Value(effectiveNotes),
              updatedAt: drift.Value(now),
            ),
          ),
        );
        if (conflict.row.receiptNumber != 'DOWN_PAYMENT' &&
            conflict.row.receiptNumber != 'INTEREST_WAIVER' &&
            conflict.row.paymentMethod != 'waiver') {
          final delta =
              conflict.row.amountPiasters - conflict.existingAmountPiasters;
          existingContractPaymentDelta[conflict.existingContractId] =
              (existingContractPaymentDelta[conflict.existingContractId] ?? 0) +
              delta;
        }
      }

      for (final entry in existingContractPaymentDelta.entries) {
        final contract = await (_db.select(_db.customerInstallments)
              ..where((t) => t.id.equals(entry.key)))
            .getSingleOrNull();
        if (contract == null) continue;
        final rawRemaining = contract.remainingPiasters - entry.value;
        final newRemaining = rawRemaining < 0 ? 0 : rawRemaining;
        await (_db.update(_db.customerInstallments)
              ..where((t) => t.id.equals(entry.key)))
            .write(
          CustomerInstallmentsCompanion(
            remainingPiasters: drift.Value(newRemaining),
            status: drift.Value(
              newRemaining == 0 ? 'completed' : contract.status,
            ),
            updatedAt: drift.Value(now),
          ),
        );
      }

      if (newInstallmentNotesMeta.isNotEmpty) {
        final existingMeta = await _loadInstallmentNotesMeta();
        final merged = <String, dynamic>{
          ...existingMeta,
          ...newInstallmentNotesMeta,
        };
        await _db.into(_db.appMeta).insertOnConflictUpdate(
              AppMetaCompanion.insert(
                key: 'installment_promissory_notes',
                value: jsonEncode(merged),
                updatedAt: now,
              ),
            );
      }

      // 5. Expenses
      for (final row in preview.newExpenses) {
        await _db
            .into(_db.expenses)
            .insert(
              ExpensesCompanion.insert(
                id: _uuid.v4(),
                branchId: branchId,
                category: row.category,
                amount: row.amountPiasters,
                note: drift.Value(row.notes),
                expenseDate: row.expenseDate,
                userId: userId,
                createdAt: now,
                updatedAt: now,
              ),
            );
      }

      // 6. Historical Sales
      for (final row in preview.newHistoricalSales) {
        await _db
            .into(_db.sales)
            .insert(
              SalesCompanion.insert(
                id: _uuid.v4(),
                branchId: branchId,
                shortRef: row.shortRef,
                cashierId: userId,
                subtotal: row.totalPiasters,
                discountType: 'none',
                total: row.totalPiasters,
                paymentMethod: row.paymentMethod,
                note: drift.Value(
                  row.customerName != null
                      ? 'مبيعات سابقة مستوردة - ${row.customerName}'
                      : 'مبيعات سابقة مستوردة',
                ),
                date: row.date,
                createdAt: now,
                updatedAt: now,
              ),
            );
      }
    });

    final expensesAdded = preview.newExpenses.length;
    final historicalSalesAdded = preview.newHistoricalSales.length;

    // Audit log + sync queue entry via TxWriter
    await _txWriter.write(
      writeFn: () async {},
      branchId: branchId,
      entity: 'excel_migration',
      entityId: 'workbook_import',
      operation: 'import',
      userId: userId,
      payload: jsonEncode({
        'productsAdded': productsAdded,
        'productsUpdated': productsUpdated,
        'customersAdded': customersAdded,
        'customersUpdated': customersUpdated,
        'suppliersAdded': suppliersAdded,
        'suppliersUpdated': suppliersUpdated,
        'installmentsAdded': installmentsAdded,
        'installmentPaymentsAdded': installmentPaymentsAdded,
        'expensesAdded': expensesAdded,
        'historicalSalesAdded': historicalSalesAdded,
      }),
    );

    return WorkbookImportResult(
      productsAdded: productsAdded,
      productsUpdated: productsUpdated,
      productsSkipped: productsSkipped,
      customersAdded: customersAdded,
      customersUpdated: customersUpdated,
      customersSkipped: customersSkipped,
      suppliersAdded: suppliersAdded,
      suppliersUpdated: suppliersUpdated,
      suppliersSkipped: suppliersSkipped,
      installmentsAdded: installmentsAdded,
      installmentPaymentsAdded: installmentPaymentsAdded,
      expensesAdded: expensesAdded,
      historicalSalesAdded: historicalSalesAdded,
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 7. HELPERS
  // ═══════════════════════════════════════════════════════════════════════════

  Future<Map<String, Map<String, dynamic>>> _loadInstallmentNotesMeta() async {
    try {
      final row = await (_db.select(
        _db.appMeta,
      )..where((t) => t.key.equals('installment_promissory_notes'))).getSingleOrNull();
      if (row == null || row.value.trim().isEmpty) return const {};
      final decoded = jsonDecode(row.value) as Map<String, dynamic>;
      final result = <String, Map<String, dynamic>>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          result[entry.key] = Map<String, dynamic>.from(entry.value as Map);
        }
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  Future<List<PartnerEntity>> _loadPartners() async {
    try {
      final row = await (_db.select(
        _db.appMeta,
      )..where((t) => t.key.equals('partners_registry'))).getSingleOrNull();
      if (row == null || row.value.trim().isEmpty) return const [];
      final decoded = jsonDecode(row.value) as List<dynamic>;
      return decoded
          .map((e) => PartnerEntity.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _saveFile(
    Uint8List bytes,
    String defaultFileName,
    String dialogTitle,
  ) async {
    String? outputPath;
    bool pickerErrored = false;
    try {
      outputPath = await FilePicker.platform.saveFile(
        dialogTitle: dialogTitle,
        fileName: defaultFileName,
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
      );
    } catch (_) {
      pickerErrored = true;
    }

    if (outputPath == null && !pickerErrored) {
      // User intentionally cancelled the save dialog
      return null;
    }
    if (outputPath == null) {
      final dir = await getApplicationDocumentsDirectory();
      outputPath = '${dir.path}/$defaultFileName';
    }
    if (!outputPath.toLowerCase().endsWith('.xlsx')) {
      outputPath = '$outputPath.xlsx';
    }
    final file = File(outputPath);
    await file.writeAsBytes(bytes, flush: true);
    return outputPath;
  }

  ExcelImportEntity? _detectEntityFromSheet(
    String sheetName,
    List<String> headers,
  ) {
    final s = _normalizeHeader(sheetName);
    if (_matchesAny(s, [
      'منتج',
      'مخزون',
      'اصناف',
      'أصناف',
      'product',
      'inventory',
      'stock',
    ])) {
      return ExcelImportEntity.products;
    }
    if (_matchesAny(s, ['عملاء', 'عميل', 'زبائن', 'customer', 'client'])) {
      return ExcelImportEntity.customers;
    }
    if (_matchesAny(s, ['مورد', 'supplier', 'vendor'])) {
      return ExcelImportEntity.suppliers;
    }
    if (_matchesAny(s, ['دفعات التقسيط', 'دفعات الاقساط', 'دفعات أقساط', 'installment payments'])) {
      return ExcelImportEntity.installmentPayments;
    }
    if (_matchesAny(s, ['تقسيط', 'اقساط', 'أقساط', 'installment']) &&
        !_matchesAny(s, ['دفعات', 'payment'])) {
      return ExcelImportEntity.installments;
    }
    if (_matchesAny(s, ['مصروف', 'مصاريف', 'expense'])) {
      return ExcelImportEntity.expenses;
    }
    if (_matchesAny(s, ['مبيعات', 'فواتير', 'sales', 'invoice'])) {
      return ExcelImportEntity.historicalSales;
    }

    // Fallback: inspect headers for arbitrary single-sheet shop files
    final joined = headers.map(_normalizeHeader).join(' ');
    if (_matchesAny(joined, ['رقم العقد', 'تاريخ الدفع', 'دفعة قسط']) &&
        _matchesAny(joined, ['المبلغ', 'طريقة الدفع'])) {
      return ExcelImportEntity.installmentPayments;
    }
    if (_matchesAny(joined, [
      'sku',
      'مقاس',
      'تكلفة',
      'سعر البيع',
      'سعر الجملة',
    ])) {
      return ExcelImportEntity.products;
    }
    if (_matchesAny(joined, ['عدد الشهور', 'عدد الاقساط', 'القسط', 'المقدم', 'دورية السداد']) &&
        _matchesAny(joined, ['متبقي', 'فائدة', 'مدفوع'])) {
      return ExcelImportEntity.installments;
    }
    if (_matchesAny(joined, ['شركة', 'مصنع', 'رصيد مستحق', 'مورد'])) {
      return ExcelImportEntity.suppliers;
    }
    if (_matchesAny(joined, ['هاتف', 'موبايل', 'phone']) &&
        _matchesAny(joined, ['عميل', 'نقاط', 'خصم'])) {
      return ExcelImportEntity.customers;
    }
    return null;
  }

  CellStyle _headerStyle() => ExcelStyleHelper.headerStyle();

  CellStyle _accentHeaderStyle() => ExcelStyleHelper.accentHeaderStyle();

  CellStyle _highlightRowStyle() =>
      ExcelStyleHelper.highlightRowStyle(isCurrency: true);

  void _appendStyledHeader(Sheet sheet, List<String> titles, CellStyle style) {
    ExcelStyleHelper.appendStyledHeader(sheet, titles, style: style);
  }

  void _styleRow(Sheet sheet, int rowIndex, int colCount, CellStyle style) {
    ExcelStyleHelper.styleRow(sheet, rowIndex, colCount, style);
  }

  void _setColumnWidths(Sheet sheet, List<double> widths) {
    ExcelStyleHelper.setColumnWidths(sheet, widths);
  }

  String _cleanText(String raw) => SafeExcelReader.cleanCellText(raw);

  String _valueAt(List<String> row, int? colIndex) {
    if (colIndex == null || colIndex < 0 || colIndex >= row.length) return '';
    return _cleanText(row[colIndex]);
  }

  bool _isRowEmpty(List<String> row) {
    if (row.every((c) => _cleanText(c).isEmpty)) return true;
    final firstCell = _cleanText(row.firstOrNull ?? '').toLowerCase();
    return firstCell.startsWith('الإجمالي') ||
        firstCell.startsWith('الاجمالي') ||
        firstCell.startsWith('المجموع') ||
        firstCell == 'total' ||
        firstCell.startsWith('total ') ||
        firstCell.startsWith('grand total');
  }

  String _normalizeHeader(String text) {
    return _toWesternDigits(_cleanText(text))
        .toLowerCase()
        .replaceAll('_', ' ')
        .replaceAll('-', ' ')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  bool _matchesAny(String normalized, List<String> keywords) {
    for (final k in keywords) {
      if (normalized.contains(_normalizeHeader(k))) return true;
    }
    return false;
  }

  String _toWesternDigits(String input) {
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      final aIdx = arabic.indexOf(ch);
      if (aIdx != -1) {
        buf.write(aIdx);
      } else {
        final pIdx = persian.indexOf(ch);
        if (pIdx != -1) {
          buf.write(pIdx);
        } else {
          buf.write(ch);
        }
      }
    }
    return buf.toString();
  }

  String _normalizePhone(String raw) {
    var cleaned = _toWesternDigits(
      _cleanText(raw),
    ).replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (cleaned.isEmpty) return '';

    // Handle scientific notation (e.g. 1.012345678E+9 or 1.012E+10) or trailing .0
    if (RegExp(r'^\d+(\.\d+)?([eE][+-]?\d+)?$').hasMatch(cleaned) &&
        (cleaned.contains('e') ||
            cleaned.contains('E') ||
            cleaned.contains('.'))) {
      final parsed = double.tryParse(cleaned);
      if (parsed != null && parsed.isFinite && parsed > 0) {
        cleaned = parsed.round().toString();
      }
    }

    // Egyptian mobile stored as number without leading 0 (10 digits starting with 1)
    if (RegExp(r'^1\d{9}$').hasMatch(cleaned)) {
      cleaned = '0$cleaned';
    }
    return cleaned.trim();
  }

  double _parseDouble(String raw) {
    var cleaned = _toWesternDigits(_cleanText(raw))
        .replaceAll(',', '')
        .replaceAll('،', '')
        .replaceAll('٬', '')
        .replaceAll('٫', '.')
        .replaceAll('ج.م', '')
        .replaceAll('جم', '')
        .replaceAll('جنيه', '')
        .replaceAll(RegExp(r'egp|l\.e\.?|le', caseSensitive: false), '')
        .replaceAll('%', '')
        .replaceAll('٪', '')
        .replaceAll('\$', '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();
    if (cleaned.isEmpty) return 0.0;
    return double.tryParse(cleaned) ?? 0.0;
  }

  int _parseInt(String raw, {int fallback = 0}) {
    final cleaned = _toWesternDigits(_cleanText(raw))
        .replaceAll(',', '')
        .replaceAll('،', '')
        .replaceAll('٬', '')
        .replaceAll('٫', '.')
        .replaceAll('%', '')
        .replaceAll('٪', '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();
    if (cleaned.isEmpty) return fallback;
    final asInt = int.tryParse(cleaned);
    if (asInt != null) return asInt;
    final asDouble = double.tryParse(cleaned);
    if (asDouble != null) return asDouble.round();
    return fallback;
  }

  DateTime? _parseDate(String raw) {
    final cleaned = _toWesternDigits(_cleanText(raw)).trim();
    if (cleaned.isEmpty) return null;

    final iso = DateTime.tryParse(cleaned);
    if (iso != null) return iso;

    // Support Excel serial dates (e.g. 46188 or 46188.5)
    final serial = double.tryParse(cleaned);
    if (serial != null && serial >= 20000 && serial <= 80000) {
      return DateTime(1899, 12, 30).add(Duration(days: serial.floor()));
    }

    // Support DD/MM/YYYY, DD-MM-YYYY, or YYYY/MM/DD
    final parts = cleaned.split(RegExp(r'[/\-]'));
    if (parts.length == 3) {
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      final c = int.tryParse(parts[2]);
      if (a != null && b != null && c != null) {
        if (a > 1900 && b >= 1 && b <= 12 && c >= 1 && c <= 31) {
          return DateTime(a, b, c);
        }
        if (c > 1900 && b >= 1 && b <= 12 && a >= 1 && a <= 31) {
          return DateTime(c, b, a);
        }
      }
    }
    return null;
  }

  String _formatDate(DateTime d) {
    final l = d.toLocal();
    return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  String _formatDateTime(DateTime d) {
    final l = d.toLocal();
    return '${_formatDate(l)} ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  String _formatPaymentMethod(String m) {
    switch (m) {
      case 'cash':
        return 'نقدي';
      case 'card':
      case 'visa':
        return 'فيزا / بطاقة';
      case 'installment':
        return 'تقسيط';
      case 'mixed':
        return 'مختلط';
      default:
        return m;
    }
  }

  String _formatInstallmentStatus(String s) {
    switch (s) {
      case 'active':
        return 'نشط';
      case 'completed':
        return 'مكتمل';
      case 'overdue':
        return 'متأخر';
      case 'cancelled':
        return 'ملغي';
      default:
        return s;
    }
  }

  String _formatPurchaseStatus(String s) {
    switch (s) {
      case 'received':
        return 'مستلمة';
      case 'cancelled':
        return 'ملغاة';
      default:
        return 'قيد الانتظار';
    }
  }

  String _formatPaymentStatus(String s) {
    switch (s) {
      case 'paid':
        return 'مدفوعة';
      case 'partial':
        return 'مدفوعة جزئياً';
      default:
        return 'غير مدفوعة';
    }
  }

  bool _isCashInstallmentPayment(
    String? receiptNumber,
    String paymentMethod,
  ) =>
      receiptNumber != 'DOWN_PAYMENT' &&
      receiptNumber != 'INTEREST_WAIVER' &&
      paymentMethod != 'waiver';

  List<InstallmentPaymentEntity> _mapInstallmentPaymentRows(
    List<InstallmentPayment> rows, {
    String? excludePaymentId,
  }) {
    return rows
        .where((p) => excludePaymentId == null || p.id != excludePaymentId)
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
  }

  Future<InstallmentAutomationSettings>
  _loadInstallmentAutomationSettings() async {
    try {
      final row = await (_db.select(_db.appMeta)
            ..where(
              (t) => t.key.equals(InstallmentAutomationSettingsService.metaKey),
            ))
          .getSingleOrNull();
      if (row != null && row.value.trim().isNotEmpty) {
        final decoded = jsonDecode(row.value) as Map<String, dynamic>;
        return InstallmentAutomationSettings.fromJson(decoded);
      }
    } catch (_) {}
    if (getIt.isRegistered<InstallmentAutomationSettingsService>()) {
      try {
        return await getIt<InstallmentAutomationSettingsService>().load();
      } catch (_) {}
    }
    return const InstallmentAutomationSettings();
  }

  void _recordMergeDeferralIfEligible({
    required String contractId,
    required InstallmentAutomationSettings autoSettings,
    required Map<String, Map<String, dynamic>> newInstallmentNotesMeta,
    required Map<String, dynamic> existingMetaSnapshot,
    required int targetInstallmentNumber,
    required int remainder,
    required int paidBeforeDeferral,
    required DateTime originalDueDate,
    required DateTime? nextPendingDueDate,
    required DateTime lastScheduleDue,
    required DateTime now,
  }) {
    if (remainder <= 0 ||
        autoSettings.underpaymentBehavior ==
            InstallmentUnderpaymentBehavior.keepOpen) {
      return;
    }
    final shouldMerge =
        autoSettings.underpaymentBehavior ==
                InstallmentUnderpaymentBehavior.alwaysMergeToLast ||
            (autoSettings.underpaymentBehavior ==
                    InstallmentUnderpaymentBehavior.mergeSmallRemainder &&
                remainder <= autoSettings.smallRemainderThresholdPiasters);
    if (!shouldMerge) return;

    final rawMeta = newInstallmentNotesMeta[contractId] ??
        (existingMetaSnapshot[contractId] is Map
            ? Map<String, dynamic>.from(existingMetaSnapshot[contractId] as Map)
            : <String, dynamic>{});
    final rawDeferrals = rawMeta['deferrals'];
    final deferrals = rawDeferrals is List
        ? rawDeferrals
            .whereType<Map>()
            .map(
              (e) => InstallmentDeferralRecord.fromMap(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList()
        : const <InstallmentDeferralRecord>[];

    final mode =
        autoSettings.underpaymentDestination ==
                InstallmentUnderpaymentDestination.next
            ? InstallmentDeferralMode.mergeRemainderIntoNext
            : InstallmentDeferralMode.mergeRemainderIntoLast;
    final destDue =
        (mode == InstallmentDeferralMode.mergeRemainderIntoNext &&
                nextPendingDueDate != null)
            ? nextPendingDueDate
            : lastScheduleDue;
    final record = InstallmentDeferralRecord(
      installmentNumber: targetInstallmentNumber,
      mode: mode,
      reason: 'ترحيل متبقي تلقائي عند استيراد إكسيل',
      deferredAt: now,
      originalDueDate: originalDueDate,
      newDueDate: destDue,
      paidBeforeDeferralPiasters: paidBeforeDeferral,
    );
    final updatedDeferrals = deferrals
        .where(
          (d) =>
              !(d.installmentNumber == targetInstallmentNumber &&
                  (d.mode == InstallmentDeferralMode.mergeRemainderIntoLast ||
                      d.mode ==
                          InstallmentDeferralMode.mergeRemainderIntoNext)),
        )
        .map((d) => d.toMap())
        .toList()
      ..add(record.toMap());
    final updatedMeta = Map<String, dynamic>.from(rawMeta);
    updatedMeta['deferrals'] = updatedDeferrals;
    newInstallmentNotesMeta[contractId] = updatedMeta;
  }

  int _computeSafeRemainingForAutomation({
    required CustomerInstallment contractRow,
    required List<InstallmentPaymentEntity> payments,
    required int uninsertedCashPiasters,
    required int pendingContractDelta,
    required int excludedOldCashPiasters,
    int? financedTotalOverride,
  }) {
    if (uninsertedCashPiasters > 0) {
      final paidCash = payments
          .where((p) => _isCashInstallmentPayment(p.receiptNumber, p.paymentMethod))
          .fold<int>(0, (sum, p) => sum + p.amountPiasters);
      final interestFromBp =
          (contractRow.principalPiasters * contractRow.interestBp / 10000)
              .round();
      final bpTotal = contractRow.principalPiasters + interestFromBp;
      final cashTotalMinusDown =
          contractRow.totalPiasters - contractRow.downPaymentPiasters;
      var totalObligation = financedTotalOverride ??
          (bpTotal > cashTotalMinusDown ? bpTotal : cashTotalMinusDown);
      if (totalObligation < cashTotalMinusDown) {
        totalObligation = cashTotalMinusDown;
      }
      final rawUpper = totalObligation - paidCash;
      final maxRemainingBeforeNow = rawUpper > contractRow.remainingPiasters
          ? rawUpper
          : contractRow.remainingPiasters;
      final candidateRemaining =
          contractRow.remainingPiasters + uninsertedCashPiasters;
      if (candidateRemaining < contractRow.remainingPiasters) {
        return contractRow.remainingPiasters;
      }
      return candidateRemaining > maxRemainingBeforeNow
          ? maxRemainingBeforeNow
          : candidateRemaining;
    }
    final adjusted =
        contractRow.remainingPiasters -
        pendingContractDelta +
        excludedOldCashPiasters;
    return adjusted > 0 ? adjusted : 0;
  }

  Future<void> _applyAutomationAroundPayment({
    required String contractId,
    String? excludePaymentId,
    int uninsertedCashPiasters = 0,
    int pendingContractDelta = 0,
    int? financedTotalOverride,
    required int paymentAmountPiasters,
    required String? rawNotes,
    required String paymentMethod,
    required String? receiptNumber,
    required InstallmentAutomationSettings autoSettings,
    required Map<String, Map<String, dynamic>> newInstallmentNotesMeta,
    required Map<String, dynamic> existingMetaSnapshot,
    required DateTime now,
    required Future<void> Function(String? effectiveNotes) writePaymentFn,
  }) async {
    final isCashPayment =
        _isCashInstallmentPayment(receiptNumber, paymentMethod);
    final hasAnyAutomation =
        autoSettings.excessBehavior == InstallmentExcessBehavior.next ||
        autoSettings.underpaymentBehavior !=
            InstallmentUnderpaymentBehavior.keepOpen;
    if (!isCashPayment || !hasAnyAutomation) {
      await writePaymentFn(rawNotes);
      return;
    }

    final contractRow = await (_db.select(_db.customerInstallments)
          ..where((t) => t.id.equals(contractId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (contractRow == null) {
      await writePaymentFn(rawNotes);
      return;
    }

    Future<List<InstallmentPayment>> fetchPayRows() =>
        (_db.select(_db.installmentPayments)
              ..where(
                (t) =>
                    t.customerInstallmentId.equals(contractId) &
                    t.deletedAt.isNull(),
              )
              ..orderBy([(t) => drift.OrderingTerm.asc(t.paidAt)]))
            .get();

    final payRows = await fetchPayRows();
    var excludedOldCash = 0;
    if (excludePaymentId != null) {
      for (final p in payRows) {
        if (p.id == excludePaymentId &&
            _isCashInstallmentPayment(p.receiptNumber, p.paymentMethod)) {
          excludedOldCash = p.amountPiasters;
          break;
        }
      }
    }
    final paymentEntities = _mapInstallmentPaymentRows(
      payRows,
      excludePaymentId: excludePaymentId,
    );

    final rawMeta = newInstallmentNotesMeta[contractId] ??
        (existingMetaSnapshot[contractId] is Map
            ? Map<String, dynamic>.from(existingMetaSnapshot[contractId] as Map)
            : <String, dynamic>{});
    final intervalDays = (rawMeta['intervalDays'] as num?)?.toInt() ?? 0;
    final firstDueDate = rawMeta['firstDueDate'] is String
        ? DateTime.tryParse(rawMeta['firstDueDate'] as String)
        : null;
    final rawDeferrals = rawMeta['deferrals'];
    final deferrals = rawDeferrals is List
        ? rawDeferrals
            .whereType<Map>()
            .map((e) => InstallmentDeferralRecord.fromMap(Map<String, dynamic>.from(e)))
            .toList()
        : const <InstallmentDeferralRecord>[];
    final rawResched = rawMeta['reschedule'] ?? rawMeta['rescheduleInfo'];
    final rescheduleInfo = rawResched is Map
        ? ContractRescheduleInfo.fromMap(Map<String, dynamic>.from(rawResched))
        : null;

    final effectiveRemaining = _computeSafeRemainingForAutomation(
      contractRow: contractRow,
      payments: paymentEntities,
      uninsertedCashPiasters: uninsertedCashPiasters,
      pendingContractDelta: pendingContractDelta,
      excludedOldCashPiasters: excludedOldCash,
      financedTotalOverride: financedTotalOverride,
    );

    final contractEntity = CustomerInstallmentEntity(
      id: contractRow.id,
      branchId: contractRow.branchId,
      saleId: contractRow.saleId,
      customerId: contractRow.customerId,
      planId: contractRow.planId,
      totalPiasters: contractRow.totalPiasters,
      downPaymentPiasters: contractRow.downPaymentPiasters,
      principalPiasters: contractRow.principalPiasters,
      interestBp: contractRow.interestBp,
      monthlyAmountPiasters: contractRow.monthlyAmountPiasters,
      remainingPiasters: effectiveRemaining,
      durationMonths: contractRow.durationMonths,
      intervalDays: intervalDays,
      firstDueDate: firstDueDate,
      startDate: contractRow.startDate,
      endDate: contractRow.endDate,
      status: contractRow.status,
      createdBy: contractRow.createdBy,
      createdAt: contractRow.createdAt,
      updatedAt: contractRow.updatedAt,
      deferrals: deferrals,
      rescheduleInfo: rescheduleInfo,
    );

    final built = InstallmentCalculator.buildScheduleWithReschedule(
      contract: contractEntity,
      payments: paymentEntities,
    );
    final pending =
        built.allocations.where((a) => !a.isPaid && a.remainingPiasters > 0).toList();
    if (pending.isEmpty) {
      await writePaymentFn(rawNotes);
      return;
    }

    final firstPending = pending.first;
    final duePiasters = firstPending.remainingPiasters;
    var effectiveNotes = rawNotes;
    if (paymentAmountPiasters > duePiasters &&
        autoSettings.excessBehavior == InstallmentExcessBehavior.next) {
      final current = effectiveNotes ?? '';
      if (!current.contains('[EXCESS_TO_NEXT]') &&
          !current.contains('[EXCESS_TO_LAST]')) {
        effectiveNotes = current.trim().isEmpty
            ? '[EXCESS_TO_NEXT]'
            : '${current.trim()} [EXCESS_TO_NEXT]';
      }
    }

    await writePaymentFn(effectiveNotes);

    if (paymentAmountPiasters <= 0 ||
        autoSettings.underpaymentBehavior ==
            InstallmentUnderpaymentBehavior.keepOpen) {
      return;
    }

    int? targetInstallmentNumber;
    int remainder = 0;
    int paidBeforeDeferral = 0;
    DateTime? originalDueDate;
    DateTime? nextPendingDueDate;
    DateTime lastScheduleDue = built.schedule.last.dueDate;

    if (paymentAmountPiasters < duePiasters) {
      targetInstallmentNumber = firstPending.entry.installmentNumber;
      remainder = duePiasters - paymentAmountPiasters;
      paidBeforeDeferral =
          firstPending.totalPaidPiasters + paymentAmountPiasters;
      originalDueDate = firstPending.entry.dueDate;
      nextPendingDueDate = pending.length > 1 ? pending[1].entry.dueDate : null;
    } else if (paymentAmountPiasters > duePiasters &&
        (effectiveNotes ?? '').contains('[EXCESS_TO_NEXT]')) {
      final payRowsAfter = await fetchPayRows();
      final paymentEntitiesAfter = _mapInstallmentPaymentRows(payRowsAfter);
      final uninsertedAfterRaw = uninsertedCashPiasters - paymentAmountPiasters;
      final uninsertedAfter =
          uninsertedCashPiasters > 0 && uninsertedAfterRaw > 0
              ? uninsertedAfterRaw
              : 0;
      final cashDelta = paymentAmountPiasters - excludedOldCash;
      final effectiveRemainingAfter = uninsertedCashPiasters > 0
          ? _computeSafeRemainingForAutomation(
              contractRow: contractRow,
              payments: paymentEntitiesAfter,
              uninsertedCashPiasters: uninsertedAfter,
              pendingContractDelta: pendingContractDelta,
              excludedOldCashPiasters: 0,
              financedTotalOverride: financedTotalOverride,
            )
          : ((effectiveRemaining - cashDelta) > 0
              ? (effectiveRemaining - cashDelta)
              : 0);
      final builtAfter = InstallmentCalculator.buildScheduleWithReschedule(
        contract: contractEntity.copyWith(
          remainingPiasters: effectiveRemainingAfter,
        ),
        payments: paymentEntitiesAfter,
      );
      if (builtAfter.schedule.isNotEmpty) {
        lastScheduleDue = builtAfter.schedule.last.dueDate;
      }
      final pendingAfter = builtAfter.allocations
          .where((a) => !a.isPaid && a.remainingPiasters > 0)
          .toList();
      for (var i = 0; i < pendingAfter.length; i++) {
        final alloc = pendingAfter[i];
        if (alloc.entry.installmentNumber >
                firstPending.entry.installmentNumber &&
            alloc.totalPaidPiasters > 0) {
          targetInstallmentNumber = alloc.entry.installmentNumber;
          remainder = alloc.remainingPiasters;
          paidBeforeDeferral = alloc.totalPaidPiasters;
          originalDueDate = alloc.entry.dueDate;
          nextPendingDueDate =
              (i + 1 < pendingAfter.length) ? pendingAfter[i + 1].entry.dueDate : null;
          break;
        }
      }
    }

    if (targetInstallmentNumber == null ||
        remainder <= 0 ||
        originalDueDate == null) {
      return;
    }

    _recordMergeDeferralIfEligible(
      contractId: contractId,
      autoSettings: autoSettings,
      newInstallmentNotesMeta: newInstallmentNotesMeta,
      existingMetaSnapshot: existingMetaSnapshot,
      targetInstallmentNumber: targetInstallmentNumber,
      remainder: remainder,
      paidBeforeDeferral: paidBeforeDeferral,
      originalDueDate: originalDueDate,
      nextPendingDueDate: nextPendingDueDate,
      lastScheduleDue: lastScheduleDue,
      now: now,
    );
  }
}
