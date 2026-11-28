import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/widgets/app_empty_state.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/customers/domain/repositories/customer_repository.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/installment_plans_cubit.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/installments_list_cubit.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installment_plans_screen.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installments_list_screen.dart';
import 'package:clothes_erp/features/installments/presentation/widgets/reschedule_installment_dialog.dart';
import 'package:clothes_erp/features/invoices/domain/entities/invoice_details_entity.dart';
import 'package:clothes_erp/features/invoices/domain/repositories/invoices_repository.dart';
import 'package:clothes_erp/features/invoices/presentation/cubits/invoices_cubit.dart';
import 'package:clothes_erp/features/invoices/presentation/screens/invoices_screen.dart';
import 'package:clothes_erp/features/shifts/domain/entities/shift_entity.dart';
import 'package:clothes_erp/features/shifts/domain/entities/shift_summary_entity.dart';
import 'package:clothes_erp/features/shifts/presentation/widgets/close_shift_dialog.dart';
import 'package:dartz/dartz.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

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

class _FakeCustomerRepo implements CustomerRepository {
  @override
  Future<Either<Failure, List<CustomerEntity>>> getCustomers({String? search}) async =>
      const Right([]);
  @override
  Future<Either<Failure, CustomerEntity?>> getCustomerById(String id) async =>
      const Right(null);
  @override
  Future<Either<Failure, void>> addCustomer(CustomerEntity customer) async =>
      const Right(null);
  @override
  Future<Either<Failure, void>> updateCustomer(CustomerEntity customer) async =>
      const Right(null);
  @override
  Future<Either<Failure, void>> deleteCustomer(String id) async =>
      const Right(null);
}

class _FakeInvoicesRepo implements InvoicesRepository {
  @override
  Future<Either<Failure, List<InvoiceDetailsEntity>>> getInvoices({
    String? cashierId,
    DateTime? fromDate,
    int limit = 50,
    String? paymentMethod,
    String? search,
    DateTime? toDate,
  }) async =>
      const Right([]);

  @override
  Future<Either<Failure, InvoiceDetailsEntity>> getInvoiceById(String id) async =>
      const Left(ServerFailure('not found'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final sl = GetIt.instance;
  late AppDatabase db;

  setUp(() async {
    await sl.reset();
    db = AppDatabase(NativeDatabase.memory());
    final authDs = _FakeAuthDs();
    final tx = TxWriter(db);
    final branch = BranchProvider(db);
    final gate = FeatureGate(db, authDs, tx, branch);
    final pin = ManagerPinService(db, tx, branch, authDs, gate);
    final facade = InstallmentsFacadeImpl(db, tx, branch, authDs, gate, pin);
    final customerRepo = _FakeCustomerRepo();
    final invoicesRepo = _FakeInvoicesRepo();

    sl.registerSingleton<AppDatabase>(db);
    sl.registerSingleton<FeatureGate>(gate);
    sl.registerSingleton<ManagerPinService>(pin);
    sl.registerSingleton<InstallmentsFacade>(facade);
    sl.registerSingleton<CustomerRepository>(customerRepo);
    sl.registerSingleton<InvoicesRepository>(invoicesRepo);
    sl.registerFactory<InstallmentsListCubit>(
      () => InstallmentsListCubit(facade, customerRepo),
    );
    sl.registerFactory<InstallmentPlansCubit>(
      () => InstallmentPlansCubit(facade),
    );
    sl.registerFactory<InvoicesCubit>(
      () => InvoicesCubit(invoicesRepo),
    );
  });

  tearDown(() async {
    await db.close();
    await sl.reset();
  });

  group('1366x768 Responsive Layout & AppEmptyState Tests', () {
    void set1366x768(WidgetTester tester) {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    testWidgets('InvoicesScreen renders AppEmptyState cleanly at 1366x768 without overflow', (tester) async {
      set1366x768(tester);
      await tester.pumpWidget(
        const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: InvoicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppEmptyState), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('InstallmentsListScreen and InstallmentPlansScreen render AppEmptyState at 1366x768 without overflow', (tester) async {
      set1366x768(tester);
      await tester.pumpWidget(
        const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: InstallmentsListScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppEmptyState), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: InstallmentPlansScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppEmptyState), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RescheduleInstallmentDialog and CloseShiftDialog fit 1366x768 without overflow', (tester) async {
      set1366x768(tester);
      final now = DateTime.now();
      final contract = CustomerInstallmentEntity(
        id: 'c-12345678',
        branchId: 'default',
        saleId: 's-1',
        customerId: 'cust-1',
        totalPiasters: 100000,
        downPaymentPiasters: 20000,
        principalPiasters: 80000,
        interestBp: 0,
        monthlyAmountPiasters: 20000,
        remainingPiasters: 60000,
        durationMonths: 4,
        startDate: now.subtract(const Duration(days: 30)),
        endDate: now.add(const Duration(days: 90)),
        status: 'active',
        createdBy: 'admin-1',
        createdAt: now,
        updatedAt: now,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: RescheduleInstallmentDialog(
                contract: contract,
                preservedPaidCount: 1,
                isPinRequired: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('تمديد المدة / إعادة جدولة العقد'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final summary = ShiftSummaryEntity(
        shift: ShiftEntity(
          id: 'sh-1',
          branchId: 'default',
          cashierId: 'admin-1',
          cashierName: 'Admin',
          openedAt: now.subtract(const Duration(hours: 8)),
          openingBalance: 10000,
          createdAt: now,
          updatedAt: now,
        ),
        cashSales: 50000,
        cardSales: 20000,
        otherSales: 0,
        cashReturns: 0,
        cashExpenses: 5000,
        expectedCashInDrawer: 55000,
        totalSalesCount: 5,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: CloseShiftDialog(
                summary: summary,
                isBlindClosing: true,
                onClose: (_) async => true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('إغلاق وتصفية الوردية'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
