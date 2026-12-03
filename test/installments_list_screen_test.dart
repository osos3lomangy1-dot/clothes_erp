import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/customers/domain/entities/customer_entity.dart';
import 'package:clothes_erp/features/customers/domain/repositories/customer_repository.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/installments_list_cubit.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installments_list_screen.dart';
import 'package:dartz/dartz.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

class FakeAuthLocalDataSource implements AuthLocalDataSource {
  UserModel? _user;
  void setUser(UserModel? user) => _user = user;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

class FakeCustomerRepository implements CustomerRepository {
  List<CustomerEntity> customers = [];
  @override
  Future<Either<Failure, List<CustomerEntity>>> getCustomers({String? search}) async => Right(customers);
  @override
  Future<Either<Failure, CustomerEntity?>> getCustomerById(String id) async {
    final match = customers.where((c) => c.id == id).firstOrNull;
    return Right(match);
  }
  @override
  Future<Either<Failure, void>> addCustomer(CustomerEntity customer) async => const Right(null);
  @override
  Future<Either<Failure, void>> updateCustomer(CustomerEntity customer) async => const Right(null);
  @override
  Future<Either<Failure, void>> deleteCustomer(String id) async => const Right(null);
}

void main() {
  final sl = GetIt.instance;
  late AppDatabase db;
  late FeatureGate gate;
  late FakeAuthLocalDataSource authDs;
  late TxWriter tx;
  late BranchProvider branch;
  late ManagerPinService pin;
  late InstallmentsFacade facade;
  late FakeCustomerRepository customerRepo;
  late UserModel admin;

  setUp(() async {
    await sl.reset();
    db = AppDatabase(NativeDatabase.memory());
    authDs = FakeAuthLocalDataSource();
    admin = UserModel(id: 'admin-1', name: 'Admin', email: 'a@a.a', role: 'admin', isActive: true, createdAt: DateTime(2026, 1, 1));
    authDs.setUser(admin);

    tx = TxWriter(db);
    branch = BranchProvider(db);
    gate = FeatureGate(db, authDs, tx, branch);
    pin = ManagerPinService(db, tx, branch, authDs, gate);
    customerRepo = FakeCustomerRepository();

    facade = InstallmentsFacadeImpl(db, tx, branch, authDs, gate, pin);

    // Register GetIt singletons
    sl.registerSingleton<AppDatabase>(db);
    sl.registerSingleton<FeatureGate>(gate);
    sl.registerSingleton<InstallmentsFacade>(facade);
    sl.registerSingleton<CustomerRepository>(customerRepo);
    sl.registerFactory<InstallmentsListCubit>(() => InstallmentsListCubit(facade, customerRepo));

    // Enable feature and set PIN
    await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: admin.id);
    await pin.setPin(pin: '1234', userId: admin.id);
  });

  tearDown(() async {
    await db.close();
    await sl.reset();
  });

  Widget buildTestWidget() {
    return const MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: InstallmentsListScreen(),
      ),
    );
  }

  testWidgets('1. renders empty state when no contracts exist', (tester) async {
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.text('إدارة عقود التقسيط'), findsOneWidget);
    expect(find.text('لا توجد عقود تقسيط مسجلة حتى الآن'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('2. renders list of contracts when contracts exist', (tester) async {
    // Seed customer
    customerRepo.customers = [
      CustomerEntity(id: 'c1', name: 'محمود أحمد', phone: '01012345678', createdAt: DateTime(2026, 1, 1)),
    ];

    // Seed sale in db
    await db.into(db.sales).insert(
      SalesCompanion.insert(
        id: 's1',
        branchId: 'b1',
        shortRef: 'REF1',
        cashierId: admin.id,
        subtotal: 100000,
        discountType: 'none',
        total: 100000,
        paymentMethod: 'installment',
        date: DateTime.now(),
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    // Seed customer in db
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c1',
        branchId: 'b1',
        name: 'محمود أحمد',
        phone: '01012345678',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    // Create contract
    await facade.createContract(
      saleId: 's1',
      customerId: 'c1',
      totalPiasters: 100000,
      downPaymentPiasters: 20000,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 6,
      startDate: DateTime.now(),
      pin: '1234',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.text('محمود أحمد'), findsOneWidget);
    expect(find.text('نشط'), findsWidgets);
    expect(find.text('الأقساط: 6 (شهري)'), findsOneWidget);
  });

  testWidgets('3. filters contracts by status when filter chip is selected', (tester) async {
    customerRepo.customers = [
      CustomerEntity(id: 'c1', name: 'عميل 1', phone: '0101', createdAt: DateTime(2026, 1, 1)),
    ];

    await db.into(db.sales).insert(
      SalesCompanion.insert(
        id: 's2',
        branchId: 'b1',
        shortRef: 'REF2',
        cashierId: admin.id,
        subtotal: 50000,
        discountType: 'none',
        total: 50000,
        paymentMethod: 'installment',
        date: DateTime.now(),
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c1',
        branchId: 'b1',
        name: 'عميل 1',
        phone: '0101',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    await facade.createContract(
      saleId: 's2',
      customerId: 'c1',
      totalPiasters: 50000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 6,
      startDate: DateTime.now(),
      pin: '1234',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.text('عميل 1'), findsOneWidget);

    // Tap on 'مكتمل' filter chip
    await tester.tap(find.text('مكتمل'));
    await tester.pumpAndSettle();

    // Since this contract is active, under 'مكتمل' filter it should show empty
    expect(find.text('لا توجد عقود مطابقة للبحث'), findsOneWidget);
  });

  test(
    '4. InstallmentsListCubit supports 4 sort modes and expanded search (guarantor, product, secondaryPhone)',
    () async {
      final now = DateTime.now();
      customerRepo.customers = [
        CustomerEntity(id: 'c1', name: 'أحمد', phone: '0101', createdAt: now),
        CustomerEntity(id: 'c2', name: 'سارة', phone: '0102', createdAt: now),
        CustomerEntity(id: 'c3', name: 'خالد', phone: '0103', createdAt: now),
      ];
      for (final c in customerRepo.customers) {
        await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: c.id,
            branchId: 'b1',
            name: c.name,
            phone: c.phone,
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
      for (final sId in ['s10', 's20', 's30']) {
        await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: sId,
            branchId: 'b1',
            shortRef: sId.toUpperCase(),
            cashierId: 'u1',
            subtotal: 100000,
            discountType: 'none',
            total: 100000,
            paymentMethod: 'installment',
            date: now,
            createdAt: now,
            updatedAt: now,
          ),
        );
      }

      // c1: overdue (firstDueDate 20 days ago), remaining 50,000
      final r1 = await facade.createContract(
        saleId: 's10',
        customerId: 'c1',
        totalPiasters: 50000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 5,
        startDate: now.subtract(const Duration(days: 50)),
        firstDueDate: now.subtract(const Duration(days: 20)),
        pin: '1234',
      );
      final id1 = r1.getOrElse(() => throw Exception()).id;
      await facade.updateContractContactInfo(
        contractId: id1,
        guarantorName: 'إبراهيم الضامن',
        guarantorPhone: '01155566677',
      );

      // c2: due in 25 days, highest remaining 200,000
      final r2 = await facade.createContract(
        saleId: 's20',
        customerId: 'c2',
        totalPiasters: 200000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now.subtract(const Duration(days: 5)),
        firstDueDate: now.add(const Duration(days: 25)),
        pin: '1234',
      );
      final id2 = r2.getOrElse(() => throw Exception()).id;
      await facade.updateContractContactInfo(
        contractId: id2,
        productDescription: 'تكييف شارب',
      );

      // c3: due in 5 days, remaining 80,000
      final r3 = await facade.createContract(
        saleId: 's30',
        customerId: 'c3',
        totalPiasters: 80000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now.subtract(const Duration(days: 25)),
        firstDueDate: now.add(const Duration(days: 5)),
        pin: '1234',
      );
      final id3 = r3.getOrElse(() => throw Exception()).id;
      await facade.updateContractContactInfo(
        contractId: id3,
        secondaryPhone: '01299988877',
      );

      final cubit = InstallmentsListCubit(facade, customerRepo);
      addTearDown(cubit.close);
      await cubit.loadContracts();
      expect(cubit.state.groupedByCustomer.length, 3);

      // Sort: most_overdue -> c1, c3, c2
      cubit.setSortBy('most_overdue');
      expect(
        cubit.state.groupedByCustomer.map((g) => g.customerId).toList(),
        ['c1', 'c3', 'c2'],
      );

      // Sort: soonest_due -> c1, c3, c2
      cubit.setSortBy('soonest_due');
      expect(
        cubit.state.groupedByCustomer.map((g) => g.customerId).toList(),
        ['c1', 'c3', 'c2'],
      );

      // Sort: highest_remaining -> c2 (200k), c3 (80k), c1 (50k)
      cubit.setSortBy('highest_remaining');
      expect(
        cubit.state.groupedByCustomer.map((g) => g.customerId).toList(),
        ['c2', 'c3', 'c1'],
      );

      // Sort: default
      cubit.setSortBy('default');
      expect(cubit.state.sortBy, 'default');

      // Search by guarantorName (Arabic normalization without hamza)
      cubit.setSearchQuery('ابراهيم');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(cubit.state.groupedByCustomer.map((g) => g.customerId).toList(), ['c1']);
      expect(cubit.state.contracts.map((c) => c.customerId).toList(), ['c1']);

      // Search by guarantorPhone
      cubit.setSearchQuery('01155566677');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(cubit.state.groupedByCustomer.map((g) => g.customerId).toList(), ['c1']);

      // Search by productDescription
      cubit.setSearchQuery('تكييف شارب');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(cubit.state.groupedByCustomer.map((g) => g.customerId).toList(), ['c2']);

      // Search by secondaryPhone
      cubit.setSearchQuery('01299988877');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(cubit.state.groupedByCustomer.map((g) => g.customerId).toList(), ['c3']);
    },
  );

  testWidgets('5. renders sort dropdown and overdue days label on contract card', (tester) async {
    final now = DateTime.now();
    customerRepo.customers = [
      CustomerEntity(id: 'c1', name: 'عميل متأخر', phone: '0101', createdAt: now),
    ];
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c1',
        branchId: 'b1',
        name: 'عميل متأخر',
        phone: '0101',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.into(db.sales).insert(
      SalesCompanion.insert(
        id: 's_late',
        branchId: 'b1',
        shortRef: 'SLATE',
        cashierId: 'u1',
        subtotal: 50000,
        discountType: 'none',
        total: 50000,
        paymentMethod: 'installment',
        date: now,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await facade.createContract(
      saleId: 's_late',
      customerId: 'c1',
      totalPiasters: 50000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 5,
      startDate: now.subtract(const Duration(days: 45)),
      firstDueDate: now.subtract(const Duration(days: 10)),
      pin: '1234',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('installments_sort_dropdown')), findsOneWidget);
    expect(find.textContaining('متأخر منذ'), findsOneWidget);
  });

  testWidgets('6. matches contract schedule next due (#4) after 3 full payments with interest and custom firstDueDate (not overdue on #1)', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final startDate = today.subtract(const Duration(days: 100));
    final firstDueDate = today.subtract(const Duration(days: 80));

    customerRepo.customers = [
      CustomerEntity(id: 'c_reg', name: 'عميل منتظم', phone: '0102', createdAt: now),
    ];
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c_reg',
        branchId: 'b1',
        name: 'عميل منتظم',
        phone: '0102',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.into(db.sales).insert(
      SalesCompanion.insert(
        id: 's_reg',
        branchId: 'b1',
        shortRef: 'SREG',
        cashierId: 'u1',
        subtotal: 500000,
        discountType: 'none',
        total: 500000,
        paymentMethod: 'installment',
        date: startDate,
        createdAt: startDate,
        updatedAt: startDate,
      ),
    );
    final createdRes = await facade.createContract(
      saleId: 's_reg',
      customerId: 'c_reg',
      totalPiasters: 500000,
      downPaymentPiasters: 0,
      interestBp: 4800, // 48% => 740,000 piasters total obligation
      interestModel: InstallmentInterestModel.percentTotal,
      durationMonths: 10,
      startDate: startDate,
      firstDueDate: firstDueDate,
      pin: '1234',
    );
    final contract = createdRes.getOrElse(() => throw StateError('failed'));
    expect(contract.monthlyAmountPiasters, 74000);

    // Pay 3 full installments (3 * 74,000 = 222,000)
    for (var i = 0; i < 3; i++) {
      await facade.recordPayment(
        contractId: contract.id,
        amountPiasters: 74000,
        paymentMethod: 'cash',
        paidAt: firstDueDate.add(Duration(days: i * 30)),
        pin: '1234',
      );
    }

    // Verify entity fallback nextDueDate points to installment #4 (firstDueDate + 3 months)
    final updatedRes = await facade.getContract(contract.id);
    final updated = updatedRes.getOrElse(() => throw StateError('missing'));
    final expectedDue4 = DateTime(
      firstDueDate.year,
      firstDueDate.month + 3,
      firstDueDate.day,
    );
    final due4 = updated.nextDueDate!;
    expect(DateTime(due4.year, due4.month, due4.day), expectedDue4);

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    final expectedDueStr =
        '${expectedDue4.year}/${expectedDue4.month.toString().padLeft(2, '0')}/${expectedDue4.day.toString().padLeft(2, '0')}';
    expect(find.textContaining('متأخر منذ'), findsNothing);
    expect(find.textContaining('القسط القادم:'), findsOneWidget);
    expect(find.textContaining(expectedDueStr), findsOneWidget);
  });

  testWidgets('7. initialOverdueOnly: true pre-filters directly to overdue contracts only', (tester) async {
    final oldStart = DateTime.now().subtract(const Duration(days: 150));
    final futureStart = DateTime.now().add(const Duration(days: 20));
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c_ovd',
        branchId: 'b1',
        name: 'عميل متأخر',
        phone: '01099000111',
        createdAt: oldStart,
        updatedAt: oldStart,
      ),
    );
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c_act',
        branchId: 'b1',
        name: 'عميل منتظم غير متأخر',
        phone: '01099000222',
        createdAt: futureStart,
        updatedAt: futureStart,
      ),
    );
    customerRepo.customers = [
      CustomerEntity(id: 'c_ovd', name: 'عميل متأخر', phone: '01099000111', createdAt: oldStart),
      CustomerEntity(id: 'c_act', name: 'عميل منتظم غير متأخر', phone: '01099000222', createdAt: futureStart),
    ];
    for (final sId in ['s_ovd', 's_act']) {
      await db.into(db.sales).insert(
        SalesCompanion.insert(
          id: sId,
          branchId: 'b1',
          shortRef: sId.toUpperCase(),
          cashierId: 'u1',
          subtotal: 30000,
          discountType: 'none',
          total: 30000,
          paymentMethod: 'installment',
          date: oldStart,
          createdAt: oldStart,
          updatedAt: oldStart,
        ),
      );
    }
    await facade.createContract(
      saleId: 's_ovd',
      customerId: 'c_ovd',
      totalPiasters: 30000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 3,
      startDate: oldStart,
      pin: '1234',
    );
    await facade.createContract(
      saleId: 's_act',
      customerId: 'c_act',
      totalPiasters: 30000,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: 3,
      startDate: futureStart,
      firstDueDate: futureStart,
      pin: '1234',
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: InstallmentsListScreen(initialOverdueOnly: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('عميل متأخر'), findsOneWidget);
    expect(find.text('عميل منتظم غير متأخر'), findsNothing);
  });
}
