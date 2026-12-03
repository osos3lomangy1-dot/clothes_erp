import 'dart:io';

import 'package:clothes_erp/core/constants/app_colors.dart';
import 'package:clothes_erp/core/constants/retail_sector.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/layout/main_layout.dart';
import 'package:clothes_erp/core/services/anomaly_radar_service.dart';
import 'package:clothes_erp/core/services/excel_workbook_models.dart';
import 'package:clothes_erp/core/services/excel_workbook_service.dart';
import 'package:clothes_erp/core/services/store_presets_engine.dart';
import 'package:clothes_erp/core/theme/app_branding.dart';
import 'package:clothes_erp/core/theme/app_theme.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:clothes_erp/features/dashboard/presentation/screens/admin_dashboard_screen.dart';
import 'package:clothes_erp/features/installments/data/services/installment_automation_settings_service.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installment_detail_screen.dart';
import 'package:clothes_erp/features/partners/domain/entities/partner_entity.dart';
import 'package:clothes_erp/features/partners/domain/repositories/partner_repository.dart';
import 'package:clothes_erp/features/pos/presentation/screens/pos_screen.dart';
import 'package:clothes_erp/features/products/domain/entities/activity_type.dart';
import 'package:clothes_erp/features/settings/data/services/activity_settings_service.dart';
import 'package:clothes_erp/features/settings/presentation/screens/system_settings_screen.dart';
import 'package:clothes_erp/features/partners/presentation/screens/partners_screen.dart';
import 'package:clothes_erp/features/shifts/presentation/screens/shift_screen.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

class _InMemoryAuthLocalDataSource implements AuthLocalDataSource {
  UserModel? _user;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

Uint8List _encodeWorkbook(Excel excel) {
  final encoded = excel.encode();
  if (encoded == null) {
    throw StateError('Failed to encode Excel workbook');
  }
  return Uint8List.fromList(encoded);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase testDb;
  late UserModel adminUser;

  setUp(() async {
    await getIt.reset();
    AppBranding.apply(AppBrandingConfig.defaults);
    await configureDependencies();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AuthLocalDataSource>(_InMemoryAuthLocalDataSource());
    tempDir = await Directory.systemTemp.createTemp('bay3ah_e2e_comp_');
    final dbFile = File(
      '${tempDir.path}${Platform.pathSeparator}comprehensive_e2e.sqlite',
    );
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    adminUser = UserModel(
      id: 'admin-comp',
      name: 'المدير العام',
      email: 'admin@bay3ah.local',
      role: 'admin',
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
    );
    await getIt<AuthLocalDataSource>().cacheUser(adminUser);

    final now = DateTime.now();
    await testDb.into(testDb.users).insertOnConflictUpdate(
          UsersCompanion.insert(
            id: adminUser.id,
            branchId: 'default',
            username: 'admin_comp',
            displayName: adminUser.name,
            passwordHash: 'h',
            passwordSalt: 's',
            role: 'admin',
            createdAt: now,
            updatedAt: now,
          ),
        );
    final gate = getIt<FeatureGate>();
    await gate.setMeta('setup.completed', '1', userId: adminUser.id);
    await getIt<ManagerPinService>().setPin(pin: '1234', userId: adminUser.id);
  });

  tearDown(() async {
    AppBranding.apply(AppBrandingConfig.defaults);
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrapScreen({
    required Widget child,
    required AuthCubit authCubit,
  }) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<AuthCubit>.value(value: authCubit),
      ],
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: MaterialApp(
          theme: AppTheme.build(
            primary: AppColors.primary,
            secondary: AppColors.secondary,
          ),
          home: child,
        ),
      ),
    );
  }

  testWidgets(
    'E2E Comprehensive 1: Calm Charcoal default palette + switching all store presets/activities (clothing, footwear, hospitality, electronics, grocery)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      // Verify Calm Charcoal defaults
      expect(AppBrandingConfig.defaults.primaryColor, const Color(0xFF263238));
      expect(AppBrandingConfig.defaults.secondaryColor, const Color(0xFF455A64));
      expect(AppColors.primary, const Color(0xFF263238));
      expect(AppColors.primaryContainer, const Color(0xFF455A64));
      expect(AppBranding.presets.first.name, 'بيعة (الافتراضي)');
      expect(AppBranding.presets.first.primary, const Color(0xFF263238));

      final gate = getIt<FeatureGate>();
      final actSvc = getIt<ActivitySettingsService>();

      // 1) Apparel & Footwear (fashion preset)
      await StorePresetsEngine.applyPreset(
        preset: StorePreset.fashion,
        featureGate: gate,
        activityService: actSvc,
        userId: adminUser.id,
      );
      var enabledActs = await actSvc.getEnabledActivities();
      expect(
        enabledActs.toSet(),
        containsAll([ActivityType.clothing, ActivityType.footwearBags]),
      );
      expect(await gate.getMeta(RetailSector.metaKey), RetailSector.apparel);
      expect(await gate.isEnabled(FeatureKeys.mobileImeiUsed), isFalse);
      expect(ActivityType.clothing.isMatrixBased, isTrue);
      expect(ActivityType.footwearBags.isMatrixBased, isTrue);

      // 2) Electronics preset -> enables mobileImeiUsed & installments
      await StorePresetsEngine.applyPreset(
        preset: StorePreset.electronics,
        featureGate: gate,
        activityService: actSvc,
        userId: adminUser.id,
      );
      enabledActs = await actSvc.getEnabledActivities();
      expect(enabledActs, contains(ActivityType.electronicsMobiles));
      expect(await gate.isEnabled(FeatureKeys.mobileImeiUsed), isTrue);
      expect(await gate.isEnabled(FeatureKeys.installments), isTrue);

      // 3) Grocery preset -> supermarket mode, turns mobileImeiUsed off
      await StorePresetsEngine.applyPreset(
        preset: StorePreset.grocery,
        featureGate: gate,
        activityService: actSvc,
        userId: adminUser.id,
      );
      enabledActs = await actSvc.getEnabledActivities();
      expect(enabledActs, contains(ActivityType.supermarketGroceries));
      expect(await gate.getMeta(RetailSector.metaKey), RetailSector.supermarket);
      expect(await gate.isEnabled(FeatureKeys.mobileImeiUsed), isFalse);

      // 4) Hospitality preset -> restaurant/cafe POS isolation renders cleanly
      await StorePresetsEngine.applyPreset(
        preset: StorePreset.hospitality,
        featureGate: gate,
        activityService: actSvc,
        userId: adminUser.id,
      );
      enabledActs = await actSvc.getEnabledActivities();
      expect(enabledActs, [ActivityType.restaurantsCafes]);
      expect(await gate.getMeta(RetailSector.metaKey), RetailSector.hospitality);
      expect(
        ActivitySettingsService.isHospitalityResolved(
          sectorMode: RetailSector.hospitality,
          enabledActivities: enabledActs,
        ),
        isTrue,
      );

      final authCubit = getIt<AuthCubit>();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          child: const MainLayout(
            currentRoute: '/pos',
            child: PosScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('التقسيط'), findsNothing);
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    'E2E Comprehensive 2: Strict FeatureGate hiding across Dashboard, Sidebar, Radar, CommandPalette (Ctrl+K), Settings Search, and PartnersScreen + re-enable',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final now = DateTime.now();
      // Seed real DB records for all locked features
      await testDb.into(testDb.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-gate-1',
              branchId: 'default',
              name: 'عميل بوابة المزايا',
              phone: '01099887766',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.suppliers).insert(
            SuppliersCompanion.insert(
              id: 'sup-gate-1',
              branchId: 'default',
              name: 'مورد الاختبار',
              phone: const Value('01011112222'),
              balance: const Value(45000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.shifts).insert(
            ShiftsCompanion.insert(
              id: 'shift-short-gate',
              branchId: 'default',
              cashierId: adminUser.id,
              openingBalance: 10000,
              openedAt: now.subtract(const Duration(hours: 6)),
              closedAt: Value(now.subtract(const Duration(hours: 1))),
              difference: const Value(-12000),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.sales).insert(
            SalesCompanion.insert(
              id: 'sale-gate-1',
              branchId: 'default',
              shortRef: 'G-001',
              cashierId: adminUser.id,
              customerId: const Value('cust-gate-1'),
              subtotal: 100000,
              discountType: 'none',
              total: 100000,
              paymentMethod: 'installment',
              date: now.subtract(const Duration(days: 5)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-gate-1',
              branchId: 'default',
              saleId: 'sale-gate-1',
              customerId: 'cust-gate-1',
              totalPiasters: 100000,
              principalPiasters: 100000,
              interestBp: 0,
              monthlyAmountPiasters: 25000,
              remainingPiasters: 75000,
              durationMonths: 4,
              status: const Value('overdue'),
              startDate: now.subtract(const Duration(days: 35)),
              endDate: now.add(const Duration(days: 90)),
              createdBy: adminUser.id,
              createdAt: now.subtract(const Duration(days: 35)),
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud-gate-waiver',
              branchId: 'default',
              userId: adminUser.id,
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst-gate-1',
              oldValue: const Value('80000'),
              newValue: const Value('75000'),
              createdAt: now.subtract(const Duration(hours: 2)),
            ),
          );
      await getIt<PartnerRepository>().savePartner(
        PartnerEntity(
          id: 'p-gate-1',
          name: 'شريك بوابة المزايا',
          percentage: 100,
          capital: 500000,
          createdAt: now,
        ),
      );

      final gate = getIt<FeatureGate>();
      await gate.setFeatureEnabled(FeatureKeys.installments, false, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.partners, false, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.suppliers, false, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.shifts, false, userId: adminUser.id);

      // 1) AnomalyRadarService suppresses waiver & shift alerts when disabled
      final radarAlerts = await AnomalyRadarService(testDb).scanRecentAnomalies(
        days: 30,
        now: now,
      );
      expect(radarAlerts.any((a) => a.type == AnomalyType.installmentWaiver), isFalse);
      expect(radarAlerts.any((a) => a.type == AnomalyType.shiftDifference), isFalse);

      // 2) Dashboard + Sidebar + Header Radar + CommandPalette (Ctrl+K)
      final authCubit = getIt<AuthCubit>();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const AdminDashboardScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.text('أقساط متأخرة'), findsNothing);
      expect(find.text('تحصيل الأقساط'), findsNothing);
      expect(find.text('مديونية الموردين'), findsNothing);
      expect(find.text('السيولة الحالية بالدرج'), findsNothing);
      expect(find.text('التقسيط'), findsNothing);
      expect(find.text('الشركاء وتوزيع الأرباح'), findsNothing);
      expect(find.text('الورديات وتصفية الدرج'), findsNothing);
      expect(find.text('المشتريات والموردين'), findsNothing);

      // Radar badge dialog must not list locked installment waiver or shift shortage
      await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('anomaly_radar_dialog')), findsOneWidget);
      expect(find.textContaining('خصومات سماح'), findsNothing);
      expect(find.textContaining('إغلاق وردية'), findsNothing);
      Navigator.of(tester.element(find.byKey(const Key('anomaly_radar_dialog')))).pop();
      await tester.pumpAndSettle();

      // CommandPalette (Ctrl+K trigger) hides installment screens/settings/contracts
      await tester.tap(find.byKey(const Key('command_palette_trigger_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('command_palette_dialog')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('command_palette_search_field')),
        'تقسيط',
      );
      await tester.pumpAndSettle();
      expect(find.text('إدارة عقود الأقساط'), findsNothing);
      expect(find.text('إعدادات التقسيط التلقائي'), findsNothing);
      expect(find.text('خطط التقسيط ونسب الفوائد'), findsNothing);
      expect(find.textContaining('عميل بوابة المزايا'), findsNothing);
      Navigator.of(tester.element(find.byKey(const Key('command_palette_dialog')))).pop();
      await tester.pumpAndSettle();

      // 3) PartnersScreen hides installment mode strip when installments locked
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const PartnersScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.text('وضع ربح التقسيط:'), findsNothing);
      expect(find.byKey(const Key('profit_mode_installments_chip')), findsNothing);

      // 4) SystemSettingsScreen search hides sub-entries while keeping feature switch visible
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const SystemSettingsScreen()),
      );
      await tester.pumpAndSettle();
      final settingsSearch = find.byKey(const Key('settings_search_field'));
      await tester.enterText(settingsSearch, 'تقسيط');
      await tester.pumpAndSettle();
      expect(find.text('سلوك التقسيط التلقائي'), findsNothing);
      expect(find.text('خطط التقسيط ونسب الفوائد'), findsNothing);

      await tester.enterText(settingsSearch, 'اقساط');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('feature_switch_installments')), findsOneWidget);

      // Re-enable all locked features and verify DB records remain intact
      await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.partners, true, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.suppliers, true, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.shifts, true, userId: adminUser.id);
      final contractsInDb = await testDb.select(testDb.customerInstallments).get();
      expect(contractsInDb.length, 1);
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    'E2E Comprehensive 3: Excel duplicate guard, automation policy on existing contracts, and Paid/Deferred wording in InstallmentDetailScreen',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final gate = getIt<FeatureGate>();
      await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: adminUser.id);
      await gate.setMeta('payment.installment', '1', userId: adminUser.id);

      // Start with keepOpen so imported partial contract remains open, then apply automation policy
      final autoSvc = getIt<InstallmentAutomationSettingsService>();
      const keepOpenSettings = InstallmentAutomationSettings(
        excessBehavior: InstallmentExcessBehavior.next,
        underpaymentBehavior: InstallmentUnderpaymentBehavior.keepOpen,
      );
      await autoSvc.save(keepOpenSettings);

      const settings = InstallmentAutomationSettings(
        excessBehavior: InstallmentExcessBehavior.next,
        underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
        underpaymentDestination: InstallmentUnderpaymentDestination.next,
        smallRemainderThresholdPiasters: 10000,
      );

      // Build Excel workbook with 1 contract (3 * 1010 EGP) + 1 payment (1000 EGP)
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
        TextCellValue('AUTO-E2E-1'),
        TextCellValue('01055667788'),
        TextCellValue('عميل إكسيل E2E'),
        DoubleCellValue(3030),
        DoubleCellValue(0),
        DoubleCellValue(0),
        IntCellValue(3),
        TextCellValue(''),
        TextCellValue('2026-10-01'),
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
        TextCellValue('AUTO-E2E-1'),
        TextCellValue('عميل إكسيل E2E'),
        TextCellValue('2026-10-05'),
        DoubleCellValue(1000),
        TextCellValue('نقدي'),
        TextCellValue('RCPT-E2E-1'),
      ]);

      final wbSvc = getIt<ExcelWorkbookService>();
      final bytes = _encodeWorkbook(excel);
      final preview1 = await wbSvc.analyzeMultiSheetWorkbook(bytes);
      final res1 = await wbSvc.executeWorkbookImport(
        preview: preview1,
        userId: adminUser.id,
      );
      expect(res1.installmentsAdded, 1);
      expect(res1.installmentPaymentsAdded, 1);

      // Re-importing same workbook skips duplicates cleanly
      final preview2 = await wbSvc.analyzeMultiSheetWorkbook(bytes);
      expect(
        preview2.issues.any((i) => i.severity == ExcelIssueSeverity.warning),
        isTrue,
      );
      final res2 = await wbSvc.executeWorkbookImport(
        preview: preview2,
        userId: adminUser.id,
      );
      expect(res2.installmentsAdded, 0);
      expect(res2.installmentPaymentsAdded, 0);

      final importedContract =
          (await testDb.select(testDb.customerInstallments).get()).single;

      // Apply automation policy on existing contract (1010 EGP paid 1000 EGP -> 10 EGP <= 100 EGP merged to next)
      await autoSvc.save(settings);
      final facade = getIt<InstallmentsFacade>();
      final appliedCount = await facade.applyAutomationPolicyToExistingContracts(
        settings,
      );
      expect(appliedCount, greaterThanOrEqualTo(1));

      // Record an excess payment (1500 EGP on ~1020 EGP remainder of installment #2)
      final payRes = await facade.recordPayment(
        contractId: importedContract.id,
        amountPiasters: 150000,
        paymentMethod: 'cash',
        notes: '[EXCESS_TO_NEXT] دفعة زائدة E2E',
        pin: '1234',
      );
      expect(payRes.isRight(), isTrue);

      final authCubit = getIt<AuthCubit>();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          child: InstallmentDetailScreen(contractId: importedContract.id),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.text('تفاصيل عقد التقسيط'), findsOneWidget);
      expect(find.textContaining('مخصوم'), findsWidgets);
      expect(find.textContaining('ترحيل'), findsWidgets);
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    'E2E Comprehensive 4: Partners 2-tab + Radar contract push/pop + ShiftScreen hides back button in root sidebar',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final now = DateTime.now();
      final gate = getIt<FeatureGate>();
      await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: adminUser.id);
      await gate.setFeatureEnabled(FeatureKeys.partners, true, userId: adminUser.id);

      // 1) PartnersScreen 2-tab + profit mode chip persistence
      await getIt<PartnerRepository>().savePartner(
        PartnerEntity(
          id: 'p-e2e-1',
          name: 'شريك E2E',
          percentage: 100,
          capital: 1000000,
          createdAt: now,
        ),
      );
      final authCubit = getIt<AuthCubit>();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const PartnersScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('partners_tab_distribution')), findsOneWidget);
      expect(find.byKey(const Key('partners_tab_capital')), findsOneWidget);
      await tester.tap(find.byKey(const Key('profit_mode_installments_chip')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('partners_tab_capital')));
      await tester.pumpAndSettle();
      expect(find.text('تفاصيل أرباح وتحصيلات التقسيط في الفترة'), findsOneWidget);

      // 2) Dashboard Radar -> push InstallmentDetailScreen -> pop back to Dashboard
      await testDb.into(testDb.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-rad-1',
              branchId: 'default',
              name: 'عميل رادار E2E',
              phone: '01077889900',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.sales).insert(
            SalesCompanion.insert(
              id: 'sale-rad-1',
              branchId: 'default',
              shortRef: 'RAD-1',
              cashierId: adminUser.id,
              customerId: const Value('cust-rad-1'),
              subtotal: 120000,
              discountType: 'none',
              total: 120000,
              paymentMethod: 'installment',
              date: now.subtract(const Duration(days: 3)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-rad-1',
              branchId: 'default',
              saleId: 'sale-rad-1',
              customerId: 'cust-rad-1',
              totalPiasters: 120000,
              principalPiasters: 120000,
              interestBp: 0,
              monthlyAmountPiasters: 30000,
              remainingPiasters: 90000,
              durationMonths: 4,
              startDate: now.subtract(const Duration(days: 3)),
              endDate: now.add(const Duration(days: 120)),
              createdBy: adminUser.id,
              createdAt: now.subtract(const Duration(days: 3)),
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.auditLogs).insert(
            AuditLogsCompanion.insert(
              id: 'aud-rad-waiver',
              branchId: 'default',
              userId: adminUser.id,
              action: 'installment_waiver_discount',
              entity: 'customer_installment',
              entityId: 'inst-rad-1',
              oldValue: const Value('95000'),
              newValue: const Value('90000'),
              createdAt: now.subtract(const Duration(minutes: 30)),
            ),
          );

      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const AdminDashboardScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      await tester.tap(find.byKey(const Key('anomaly_radar_header_badge')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('anomaly_radar_dialog')), findsOneWidget);

      await tester.tap(find.byKey(const Key('radar_evidence_item_0_0')));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('تفاصيل عقد التقسيط'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_forward_rounded).first);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('لوحة تحكم المدير العام'), findsOneWidget);

      // 3) ShiftScreen inside MainLayout root (no pop route) hides back button
      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          child: const MainLayout(
            currentRoute: '/shifts',
            child: ShiftScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('إدارة الورديات وتصفية الدرج'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

      expect(errors, isEmpty);
    },
  );
}
