import 'dart:io';

import 'package:clothes_erp/core/constants/app_colors.dart';
import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/theme/app_theme.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installments_list_screen.dart';
import 'package:clothes_erp/features/inventory/presentation/screens/inventory_screen.dart';
import 'package:clothes_erp/features/invoices/presentation/screens/invoices_screen.dart';
import 'package:clothes_erp/features/pos/presentation/cubits/pos_cubit.dart';
import 'package:clothes_erp/features/pos/presentation/screens/pos_screen.dart';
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
    tempDir = await Directory.systemTemp.createTemp('bay3ah_scroll_stab_');
    final dbFile = File('${tempDir.path}${Platform.pathSeparator}scroll.sqlite');
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);

    await getIt<AuthLocalDataSource>().cacheUser(
      UserModel(
        id: 'admin-scroll',
        name: 'مدير الاستقرار',
        email: 'scroll@bay3ah.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    final gate = getIt<FeatureGate>();
    await gate.setFeatureEnabled(
      FeatureKeys.installments,
      true,
      userId: 'admin-scroll',
    );
    await gate.setMeta('payment.installment', '1', userId: 'admin-scroll');
    await gate.setMeta('setup.completed', '1', userId: 'admin-scroll');
  });

  tearDown(() async {
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    '10x rapid navigation & fast scroll stability across POS, Invoices, Installments, and Inventory (0 UI/disposed/overflow errors)',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add(d);
        prev?.call(d);
      };
      addTearDown(() => FlutterError.onError = prev);

      final branchId = await getIt<BranchProvider>().getBranchId();
      final now = DateTime.now();

      await testDb.transaction(() async {
        await testDb.into(testDb.categories).insert(
              CategoriesCompanion.insert(
                id: 'cat_scroll',
                branchId: branchId,
                name: 'ملابس',
                createdAt: now,
                updatedAt: now,
              ),
            );

        await testDb.batch((batch) {
          // 100 Customers
          batch.insertAll(
            testDb.customers,
            List.generate(
              100,
              (i) => CustomersCompanion.insert(
                id: 'cust_sc_$i',
                branchId: branchId,
                name: 'عميل تمرير $i',
                phone: '010${(20000000 + i)}',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          // 500 Products + 500 ProductVariants
          batch.insertAll(
            testDb.products,
            List.generate(
              500,
              (i) => ProductsCompanion.insert(
                id: 'prod_sc_$i',
                branchId: branchId,
                name: 'تيشيرت قطن $i',
                categoryId: 'cat_scroll',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );
          batch.insertAll(
            testDb.productVariants,
            List.generate(
              500,
              (i) => ProductVariantsCompanion.insert(
                id: 'var_sc_$i',
                branchId: branchId,
                productId: 'prod_sc_$i',
                sku: 'SKU-SC-$i',
                size: 'L',
                color: 'أسود',
                costPrice: 10000,
                sellPrice: 20000,
                quantity: const Value(25),
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );

          // 300 Sales + 300 SaleItems
          batch.insertAll(
            testDb.sales,
            List.generate(
              300,
              (i) => SalesCompanion.insert(
                id: 'sale_sc_$i',
                branchId: branchId,
                shortRef: 'SC-$i',
                cashierId: 'admin-scroll',
                customerId: Value('cust_sc_${i % 100}'),
                subtotal: 20000,
                discountType: 'none',
                total: 20000,
                paymentMethod: i < 100 ? 'installment' : 'cash',
                date: now.subtract(Duration(hours: i)),
                createdAt: now.subtract(Duration(hours: i)),
                updatedAt: now,
              ),
            ),
          );
          batch.insertAll(
            testDb.saleItems,
            List.generate(
              300,
              (i) => SaleItemsCompanion.insert(
                id: 'si_sc_$i',
                branchId: branchId,
                saleId: 'sale_sc_$i',
                variantId: 'var_sc_${i % 500}',
                productName: 'تيشيرت قطن ${i % 500}',
                color: 'أسود',
                size: 'L',
                qty: 1,
                priceSnapshot: 20000,
                costSnapshot: 10000,
                lineTotal: 20000,
                createdAt: now,
              ),
            ),
          );

          // 100 CustomerInstallments
          batch.insertAll(
            testDb.customerInstallments,
            List.generate(
              100,
              (i) => CustomerInstallmentsCompanion.insert(
                id: 'inst_sc_$i',
                branchId: branchId,
                saleId: 'sale_sc_$i',
                customerId: 'cust_sc_$i',
                totalPiasters: 20000,
                principalPiasters: 20000,
                interestBp: 1000,
                monthlyAmountPiasters: 5000,
                remainingPiasters: 15000,
                durationMonths: 4,
                startDate: now.subtract(Duration(days: i)),
                endDate: now.add(const Duration(days: 120)),
                status: Value(i % 4 == 0 ? 'overdue' : 'active'),
                createdBy: 'admin-scroll',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          );
        });
      });

      final shiftDs = getIt<ShiftLocalDataSource>();
      await shiftDs.setShiftsEnabled(true);
      await shiftDs.openShift(
        openingBalance: 50000,
        cashierId: 'admin-scroll',
        cashierName: 'مدير الاستقرار',
      );

      final authCubit = getIt<AuthCubit>();
      final posCubit = getIt<PosCubit>()..init();
      final shiftCubit = getIt<ShiftCubit>()..loadShiftData();
      addTearDown(() async {
        await posCubit.close();
        await shiftCubit.close();
      });

      Widget wrap(Widget child) {
        return MultiBlocProvider(
          providers: [
            BlocProvider<AuthCubit>.value(value: authCubit),
            BlocProvider<PosCubit>.value(value: posCubit),
            BlocProvider<ShiftCubit>.value(value: shiftCubit),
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

      Future<void> scrollFirstList() async {
        final scrollables = find.byType(Scrollable);
        if (scrollables.evaluate().isNotEmpty) {
          await tester.drag(
            scrollables.first,
            const Offset(0, -500),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 200));
        }
      }

      for (var cycle = 0; cycle < 10; cycle++) {
        // 1) PosScreen
        await tester.pumpWidget(wrap(const PosScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await scrollFirstList();

        // 2) InvoicesScreen
        await tester.pumpWidget(wrap(const InvoicesScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await scrollFirstList();

        // 3) InstallmentsListScreen
        await tester.pumpWidget(wrap(const InstallmentsListScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await scrollFirstList();

        // 4) InventoryScreen
        await tester.pumpWidget(wrap(const InventoryScreen()));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await scrollFirstList();
      }

      expect(
        errors,
        isEmpty,
        reason:
            'Unexpected UI/overflow/disposed errors during 10 scroll cycles: '
            '${errors.map((e) => e.exceptionAsString()).join("\n---\n")}',
      );
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

