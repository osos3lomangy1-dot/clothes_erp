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
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installment_detail_screen.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installments_list_screen.dart';
import 'package:clothes_erp/features/pos/presentation/cubits/pos_cubit.dart';
import 'package:clothes_erp/features/pos/presentation/screens/pos_screen.dart';
import 'package:clothes_erp/features/pos/presentation/widgets/installment_checkout_dialog.dart';
import 'package:clothes_erp/features/returns/presentation/cubits/returns_cubit.dart';
import 'package:clothes_erp/features/returns/presentation/screens/return_screen.dart';
import 'package:clothes_erp/features/shifts/data/datasources/shift_local_data_source.dart';
import 'package:clothes_erp/features/shifts/presentation/cubits/shift_cubit.dart';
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
    tempDir = await Directory.systemTemp.createTemp('bay3ah_e2e_ui_');
    final dbFile = File('${tempDir.path}${Platform.pathSeparator}ui_e2e.sqlite');
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    final auth = getIt<AuthLocalDataSource>();
    await auth.cacheUser(
      UserModel(
        id: 'admin-ui',
        name: 'مدير UI',
        email: 'admin@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      ),
    );
  });

  tearDown(() async {
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'UI E2E: PosScreen + InstallmentCheckoutDialog Arabic waiver -> InstallmentDetailScreen -> ReturnScreen with zero overflows',
    (tester) async {
      final capturedErrors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        capturedErrors.add(details);
        previousOnError?.call(details);
      };
      addTearDown(() {
        FlutterError.onError = previousOnError;
      });

      final gate = getIt<FeatureGate>();
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-ui',
      );
      await gate.setMeta('payment.installment', '1', userId: 'admin-ui');
      await gate.setMeta('setup.completed', '1', userId: 'admin-ui');
      await getIt<ManagerPinService>().setPin(pin: '1234', userId: 'admin-ui');

      final now = DateTime.now();
      await testDb.into(testDb.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-ui-1',
              branchId: 'default',
              name: 'ملابس',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.products).insert(
            ProductsCompanion.insert(
              id: 'prod-ui-1',
              branchId: 'default',
              name: 'تيشيرت UI E2E',
              categoryId: 'cat-ui-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.productVariants).insert(
            ProductVariantsCompanion.insert(
              id: 'var-ui-1',
              branchId: 'default',
              productId: 'prod-ui-1',
              sku: 'SKU-UI-1',
              color: 'أزرق',
              size: 'M',
              costPrice: 40000,
              sellPrice: 100000,
              quantity: const Value(10),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await testDb.into(testDb.customers).insert(
            CustomersCompanion.insert(
              id: 'cust-ui-1',
              branchId: 'default',
              name: 'عميل UI تقسيط',
              phone: '01099887766',
              createdAt: now,
              updatedAt: now,
            ),
          );

      final shiftDs = getIt<ShiftLocalDataSource>();
      await shiftDs.setShiftsEnabled(true);
      await shiftDs.openShift(
        openingBalance: 100000,
        cashierId: 'admin-ui',
        cashierName: 'مدير UI',
      );

      final authCubit = getIt<AuthCubit>();
      final posCubit = getIt<PosCubit>()..init();
      final shiftCubit = getIt<ShiftCubit>()..loadShiftData();
      final theme = AppTheme.build(
        primary: AppColors.primary,
        secondary: AppColors.secondary,
      );

      // 1. Render PosScreen & verify product appears without overflows
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<AuthCubit>.value(value: authCubit),
            BlocProvider<PosCubit>.value(value: posCubit),
            BlocProvider<ShiftCubit>.value(value: shiftCubit),
          ],
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MaterialApp(
              theme: theme,
              home: const PosScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('تيشيرت UI E2E'), findsWidgets);

      // 2. Open InstallmentCheckoutDialog, enter down payment & Arabic waiver, verify live preview
      final e2eCustomer = CustomerEntity(
        id: 'cust-ui-1',
        name: 'عميل UI تقسيط',
        phone: '01099887766',
        createdAt: now,
      );
      InstallmentCheckoutConfig? dialogResult;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.rtl,
          child: MaterialApp(
            theme: theme,
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('e2e_open_inst_dialog'),
                    onPressed: () async {
                      dialogResult = await showDialog<InstallmentCheckoutConfig>(
                        context: ctx,
                        builder: (_) => InstallmentCheckoutDialog(
                          plans: const [],
                          totalPiasters: 100000,
                          pinRequired: true,
                          customer: e2eCustomer,
                        ),
                      );
                    },
                    child: const Text('فتح التقسيط'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('e2e_open_inst_dialog')));
      await tester.pumpAndSettle();

      final downField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText?.contains('المقدم') ?? false),
      );
      await tester.enterText(downField.first, '200');
      await tester.pumpAndSettle();

      final waiverField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText?.contains('خصم سماح') ?? false),
      );
      await tester.enterText(waiverField.first, '١٠٠');
      await tester.pumpAndSettle();

      expect(find.text('خصم السماح / الجبر:'), findsOneWidget);
      expect(find.text('-100.00 ج.م'), findsOneWidget);

      final pinField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText?.contains('PIN') ?? false),
      );
      await tester.enterText(pinField.first, '1234');
      await tester.pumpAndSettle();

      await tester.tap(find.text('تأكيد التقسيط'));
      await tester.pumpAndSettle();

      expect(dialogResult, isNotNull);
      expect(dialogResult!.downPaymentPiasters, 20000);
      expect(dialogResult!.waivedPiasters, 10000);

      // 3. Persist contract + waiver via InstallmentsFacade & verify InstallmentsListScreen + InstallmentDetailScreen
      await testDb.into(testDb.sales).insert(
            SalesCompanion.insert(
              id: 'sale-ui-1',
              branchId: 'default',
              shortRef: 'INV-UI-1',
              cashierId: 'admin-ui',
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
      final cRes = await facade.createContract(
        saleId: 'sale-ui-1',
        customerId: 'cust-ui-1',
        totalPiasters: 100000,
        downPaymentPiasters: dialogResult!.downPaymentPiasters,
        interestBp: dialogResult!.interestBp,
        interestModel: dialogResult!.interestModel,
        durationMonths: dialogResult!.durationMonths,
        startDate: now,
        pin: dialogResult!.pin,
      );
      final created = cRes.getOrElse(() => throw Exception());
      await facade.applyWaiverDiscount(
        contractId: created.id,
        waiverPiasters: dialogResult!.waivedPiasters,
        reason: 'خصم سماح UI E2E',
        pin: dialogResult!.pin,
      );

      await tester.pumpWidget(
        BlocProvider<AuthCubit>.value(
          value: authCubit,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MaterialApp(
              theme: theme,
              home: const InstallmentsListScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('عميل UI تقسيط'), findsWidgets);

      await tester.pumpWidget(
        BlocProvider<AuthCubit>.value(
          value: authCubit,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MaterialApp(
              theme: theme,
              home: InstallmentDetailScreen(contractId: created.id),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.textContaining('خصم سماح / جبر'), findsWidgets);

      // 4. Quick render verification for ReturnScreen
      final returnsCubit = getIt<ReturnsCubit>();
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<AuthCubit>.value(value: authCubit),
            BlocProvider<ReturnsCubit>.value(value: returnsCubit),
          ],
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MaterialApp(
              theme: theme,
              home: const ReturnScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(
        capturedErrors,
        isEmpty,
        reason: 'Expected zero FlutterError / RenderFlex overflow across UI E2E screens',
      );
    },
  );
}
