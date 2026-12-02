import 'dart:io';

import 'package:clothes_erp/core/constants/app_colors.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/theme/app_theme.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/customers/presentation/screens/customer_screen.dart';
import 'package:clothes_erp/features/dashboard/presentation/screens/admin_dashboard_screen.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installment_detail_screen.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installments_list_screen.dart';
import 'package:clothes_erp/features/inventory/presentation/screens/inventory_screen.dart';
import 'package:clothes_erp/features/invoices/presentation/screens/invoices_screen.dart';
import 'package:clothes_erp/features/partners/presentation/screens/partners_screen.dart';
import 'package:clothes_erp/features/pos/presentation/cubits/pos_cubit.dart';
import 'package:clothes_erp/features/pos/presentation/screens/pos_screen.dart';
import 'package:clothes_erp/features/pos/presentation/widgets/installment_checkout_dialog.dart';
import 'package:clothes_erp/features/purchases/presentation/screens/purchases_screen.dart';
import 'package:clothes_erp/features/reports/presentation/screens/reports_screen.dart';
import 'package:clothes_erp/features/returns/presentation/cubits/returns_cubit.dart';
import 'package:clothes_erp/features/returns/presentation/screens/return_screen.dart';
import 'package:clothes_erp/features/settings/presentation/screens/system_settings_screen.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:clothes_erp/features/shifts/presentation/cubits/shift_cubit.dart';
import 'package:clothes_erp/features/shifts/presentation/screens/shift_screen.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase testDb;

  setUp(() async {
    await getIt.reset();
    await configureDependencies();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AuthLocalDataSource>(_InMemoryAuthLocalDataSource());
    tempDir = await Directory.systemTemp.createTemp('bay3ah_ui_journeys_');
    final dbFile = File('${tempDir.path}${Platform.pathSeparator}ui_j.sqlite');
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    await getIt<AuthLocalDataSource>().cacheUser(
      UserModel(
        id: 'admin-j',
        name: 'مدير الرحلات',
        email: 'admin@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    final gate = getIt<FeatureGate>();
    await gate.setFeatureEnabled(
      FeatureKeys.installments,
      true,
      userId: 'admin-j',
    );
    await gate.setMeta('payment.installment', '1', userId: 'admin-j');
    await gate.setMeta('setup.completed', '1', userId: 'admin-j');
    await getIt<ManagerPinService>().setPin(pin: '1234', userId: 'admin-j');
  });

  tearDown(() async {
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrapScreen({
    required Widget child,
    required AuthCubit authCubit,
    ThemeData? theme,
    List<BlocProvider> extraProviders = const [],
  }) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<AuthCubit>.value(value: authCubit),
        ...extraProviders,
      ],
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: MaterialApp(
          theme: theme ??
              AppTheme.build(
                primary: AppColors.primary,
                secondary: AppColors.secondary,
              ),
          home: child,
        ),
      ),
    );
  }

  testWidgets(
    'UI Journey 1: Shift + POS + InstallmentCheckoutDialog (down+waiver preview) -> InstallmentsList & Detail',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final now = DateTime.now();
      await testDb.into(testDb.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-j1',
              branchId: 'default',
              name: 'أحذية',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.products).insert(
            ProductsCompanion.insert(
              id: 'prod-j1',
              branchId: 'default',
              name: 'حذاء رياضي J1',
              categoryId: 'cat-j1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-j1',
              branchId: 'default',
              productId: 'prod-j1',
              sku: 'SKU-J1',
              color: 'أبيض',
              size: '42',
              costPrice: 30000,
              sellPrice: 100000,
              quantity: const Value(5),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-j1',
              branchId: 'default',
              name: 'عميل رحلة 1',
              phone: '01011122233',
              createdAt: now,
              updatedAt: now,
            ),
          );

      final shiftDs = getIt<ShiftLocalDataSource>();
      await shiftDs.setShiftsEnabled(true);
      await shiftDs.openShift(
        openingBalance: 50000,
        cashierId: 'admin-j',
        cashierName: 'مدير الرحلات',
      );

      final authCubit = getIt<AuthCubit>();
      final posCubit = getIt<PosCubit>()..init();
      final shiftCubit = getIt<ShiftCubit>()..loadShiftData();

      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          extraProviders: [
            BlocProvider<PosCubit>.value(value: posCubit),
            BlocProvider<ShiftCubit>.value(value: shiftCubit),
          ],
          child: const PosScreen(),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('حذاء رياضي J1'), findsWidgets);

      final cust = CustomerEntity(
        id: 'cust-j1',
        name: 'عميل رحلة 1',
        phone: '01011122233',
        createdAt: now,
      );
      InstallmentCheckoutConfig? cfg;
      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          child: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('j1_open_inst'),
                  onPressed: () async {
                    cfg = await showDialog<InstallmentCheckoutConfig>(
                      context: ctx,
                      builder: (_) => InstallmentCheckoutDialog(
                        plans: const [],
                        totalPiasters: 100000,
                        pinRequired: true,
                        customer: cust,
                      ),
                    );
                  },
                  child: const Text('فتح التقسيط'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('j1_open_inst')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.labelText?.contains('المقدم') ?? false),
        ).first,
        '200',
      );
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.labelText?.contains('خصم سماح') ?? false),
        ).first,
        '100',
      );
      await tester.pumpAndSettle();
      expect(find.text('خصم السماح / الجبر:'), findsOneWidget);
      expect(find.text('-100.00 ج.م'), findsOneWidget);

      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.labelText?.contains('PIN') ?? false),
        ).first,
        '1234',
      );
      await tester.tap(find.text('تأكيد التقسيط'));
      await tester.pumpAndSettle();
      expect(cfg, isNotNull);

      await testDb.into(testDb.sales).insert(
            SalesCompanion.insert(
              id: 'sale-j1',
              branchId: 'default',
              shortRef: 'INV-J1',
              cashierId: 'admin-j',
              subtotal: 100000,
              discountType: 'none',
              total: 100000,
              paymentMethod: 'installment',
              date: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
      final facade = getIt<InstallmentsFacade>();
      final created = (await facade.createContract(
        saleId: 'sale-j1',
        customerId: 'cust-j1',
        totalPiasters: 100000,
        downPaymentPiasters: cfg!.downPaymentPiasters,
        interestBp: cfg!.interestBp,
        interestModel: cfg!.interestModel,
        durationMonths: cfg!.durationMonths,
        startDate: now,
        pin: cfg!.pin,
      ))
          .getOrElse(() => throw Exception());
      await facade.applyWaiverDiscount(
        contractId: created.id,
        waiverPiasters: cfg!.waivedPiasters,
        reason: 'سماح J1',
        pin: cfg!.pin,
      );

      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const InstallmentsListScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('عميل رحلة 1'), findsWidgets);

      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          child: InstallmentDetailScreen(contractId: created.id),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('خصم سماح / جبر'), findsWidgets);
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    'UI Journey 2: InvoicesScreen + ReturnScreen render cleanly with zero overflows',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final authCubit = getIt<AuthCubit>();
      final returnsCubit = getIt<ReturnsCubit>();

      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const InvoicesScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          extraProviders: [
            BlocProvider<ReturnsCubit>.value(value: returnsCubit),
          ],
          child: const ReturnScreen(),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(errors, isEmpty);
    },
  );

  testWidgets(
    'UI Journey 3: Quick navigation across main ERP screens with 0 UI errors',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final authCubit = getIt<AuthCubit>();
      final screens = <Widget>[
        const AdminDashboardScreen(),
        const InventoryScreen(),
        const PurchasesScreen(),
        const CustomerScreen(),
        const ReportsScreen(),
        const PartnersScreen(),
        const SystemSettingsScreen(),
      ];

      for (final screen in screens) {
        await tester.pumpWidget(wrapScreen(authCubit: authCubit, child: screen));
        await tester.pumpAndSettle(const Duration(seconds: 1));
      }

      expect(
        errors,
        isEmpty,
        reason: 'Expected zero UI errors/overflows across all main screens',
      );
    },
  );

  testWidgets(
    'UI Journey 4: Interactive dialogs & tabs in InventoryScreen, CustomerScreen, PurchasesScreen, and ShiftScreen',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final authCubit = getIt<AuthCubit>();
      final shiftCubit = getIt<ShiftCubit>()..loadShiftData();

      // 1. InventoryScreen render + tab switch
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const InventoryScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      final allTab = find.byKey(const Key('inventory_tab_all'));
      if (allTab.evaluate().isNotEmpty) {
        await tester.tap(allTab);
        await tester.pumpAndSettle();
      }

      // 2. CustomerScreen render + open Add Customer dialog & close it
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const CustomerScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      final addCustBtn = find.byKey(const Key('add_customer_btn'));
      expect(addCustBtn, findsOneWidget);
      await tester.tap(addCustBtn);
      await tester.pumpAndSettle();
      final cancelBtn = find.text('إلغاء');
      if (cancelBtn.evaluate().isNotEmpty) {
        await tester.tap(cancelBtn.last);
        await tester.pumpAndSettle();
      }

      // 3. PurchasesScreen render + verify new purchase invoice action exists
      await tester.pumpWidget(
        wrapScreen(authCubit: authCubit, child: const PurchasesScreen()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('فاتورة شراء جديدة'), findsWidgets);

      // 4. ShiftScreen render
      await tester.pumpWidget(
        wrapScreen(
          authCubit: authCubit,
          extraProviders: [
            BlocProvider<ShiftCubit>.value(value: shiftCubit),
          ],
          child: const ShiftScreen(),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(
        errors,
        isEmpty,
        reason: 'Expected zero UI errors/overflows across interactive screens',
      );
    },
  );
}

