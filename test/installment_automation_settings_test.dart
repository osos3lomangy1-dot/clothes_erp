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
import 'package:clothes_erp/features/installments/data/services/installment_automation_settings_service.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_schedule_entry.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:clothes_erp/features/installments/presentation/cubits/installments_list_cubit.dart';
import 'package:clothes_erp/features/installments/presentation/screens/installment_detail_screen.dart';
import 'package:clothes_erp/features/installments/presentation/screens/record_payment_screen.dart';
import 'package:clothes_erp/features/installments/presentation/widgets/defer_installment_dialog.dart';
import 'package:dartz/dartz.dart';
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

class _FakeAuth implements AuthLocalDataSource {
  UserModel _user = UserModel(
    id: 'u_auto',
    name: 'مدير',
    email: 'auto@bay3ah.local',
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

class _FakeCustomerRepo implements CustomerRepository {
  List<CustomerEntity> customers = [];
  @override
  Future<Either<Failure, List<CustomerEntity>>> getCustomers({
    String? search,
  }) async => Right(customers);
  @override
  Future<Either<Failure, CustomerEntity?>> getCustomerById(String id) async =>
      Right(customers.where((c) => c.id == id).firstOrNull);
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

void main() {
  final sl = GetIt.instance;
  late AppDatabase db;
  late BranchProvider bp;
  late TxWriter tx;
  late _FakeAuth auth;
  late FeatureGate gate;
  late ManagerPinService pin;
  late InstallmentsFacadeImpl facade;
  late InstallmentAutomationSettingsService autoService;
  late _FakeCustomerRepo customerRepo;

  setUp(() async {
    await sl.reset();
    db = AppDatabase(NativeDatabase.memory());
    bp = BranchProvider(db);
    tx = TxWriter(db);
    auth = _FakeAuth();
    gate = FeatureGate(db, auth, tx, bp);
    await gate.setFeatureEnabled(
      FeatureKeys.installments,
      true,
      userId: 'u_auto',
    );
    pin = ManagerPinService(db, tx, bp, auth, gate);
    await pin.setPin(pin: '1234', userId: 'u_auto');
    facade = InstallmentsFacadeImpl(db, tx, bp, auth, gate, pin);
    autoService = InstallmentAutomationSettingsService(db);
    customerRepo = _FakeCustomerRepo();

    sl.registerSingleton<AppDatabase>(db);
    sl.registerSingleton<FeatureGate>(gate);
    sl.registerSingleton<ManagerPinService>(pin);
    sl.registerSingleton<InstallmentsFacade>(facade);
    sl.registerSingleton<CustomerRepository>(customerRepo);
    sl.registerSingleton<InstallmentAutomationSettingsService>(autoService);

    final now = DateTime(2026, 10, 1);
    await db.into(db.users).insert(
          UsersCompanion.insert(
            id: 'u_auto',
            branchId: 'b1',
            username: 'admin_auto',
            displayName: 'مدير',
            role: 'admin',
            passwordHash: 'h',
            passwordSalt: 's',
            createdAt: now,
            updatedAt: now,
          ),
        );
  });

  tearDown(() async {
    await db.close();
    await sl.reset();
  });

  Future<String> seedContract({
    String saleId = 's_auto_1',
    int total = 30000,
    int durationMonths = 3,
  }) async {
    final now = DateTime(2026, 10, 1);
    customerRepo.customers = [
      CustomerEntity(
        id: 'c_auto',
        name: 'عميل تلقائي',
        phone: '01011223344',
        createdAt: now,
      ),
    ];
    await db.into(db.customers).insert(
          CustomersCompanion.insert(
            id: 'c_auto',
            branchId: 'b1',
            name: 'عميل تلقائي',
            phone: '01011223344',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.sales).insert(
          SalesCompanion.insert(
            id: saleId,
            branchId: 'b1',
            shortRef: 'SAUTO1',
            cashierId: 'u_auto',
            subtotal: total,
            discountType: 'none',
            total: total,
            paymentMethod: 'installment',
            date: now,
            createdAt: now,
            updatedAt: now,
          ),
        );
    final res = await facade.createContract(
      saleId: saleId,
      customerId: 'c_auto',
      totalPiasters: total,
      downPaymentPiasters: 0,
      interestBp: 0,
      interestModel: InstallmentInterestModel.fixed,
      durationMonths: durationMonths,
      startDate: now,
      firstDueDate: now.add(const Duration(days: 30)),
      pin: '1234',
    );
    return res.getOrElse(() => throw StateError('failed')).id;
  }

  test('InstallmentAutomationSettingsService persists and loads all 6 settings with safe defaults', () async {
    final defaults = await autoService.load();
    expect(defaults.excessBehavior, InstallmentExcessBehavior.last);
    expect(
      defaults.underpaymentBehavior,
      InstallmentUnderpaymentBehavior.keepOpen,
    );
    expect(defaults.smallRemainderThresholdPiasters, 500);
    expect(defaults.waiverBehavior, InstallmentWaiverBehavior.distribute);
    expect(defaults.defaultListSort, 'default');
    expect(defaults.autoOpenWhatsAppReceiptAfterPayment, isFalse);

    const updated = InstallmentAutomationSettings(
      excessBehavior: InstallmentExcessBehavior.next,
      underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
      smallRemainderThresholdPiasters: 1000,
      waiverBehavior: InstallmentWaiverBehavior.fromLast,
      defaultListSort: 'most_overdue',
      autoOpenWhatsAppReceiptAfterPayment: true,
    );
    await autoService.save(updated);

    final reloaded = await InstallmentAutomationSettingsService(db).load();
    expect(reloaded.excessBehavior, InstallmentExcessBehavior.next);
    expect(
      reloaded.underpaymentBehavior,
      InstallmentUnderpaymentBehavior.mergeSmallRemainder,
    );
    expect(reloaded.smallRemainderThresholdPiasters, 1000);
    expect(reloaded.waiverBehavior, InstallmentWaiverBehavior.fromLast);
    expect(reloaded.defaultListSort, 'most_overdue');
    expect(reloaded.autoOpenWhatsAppReceiptAfterPayment, isTrue);
  });

  test('InstallmentsListCubit applies defaultListSort on initial load and allows manual override', () async {
    await autoService.save(
      const InstallmentAutomationSettings(defaultListSort: 'most_overdue'),
    );
    final cubit = InstallmentsListCubit(facade, customerRepo);
    await cubit.loadContracts();
    expect(cubit.state.sortBy, 'most_overdue');

    cubit.setSortBy('highest_remaining');
    expect(cubit.state.sortBy, 'highest_remaining');
    await cubit.close();
  });

  testWidgets('DeferInstallmentDialog adapts options for unpaid vs partially paid installments', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final entry = InstallmentScheduleEntry(
      installmentNumber: 1,
      dueDate: DateTime(2026, 11, 1),
      amountPiasters: 10000,
      principalComponentPiasters: 10000,
      interestComponentPiasters: 0,
    );

    // 1) Unpaid installment: shows 2 main options + ExpansionTile('خيارات متقدمة')
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: DeferInstallmentDialog(
            entry: entry,
            isPinRequired: false,
            isPartiallyPaid: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('defer_custom_date_radio')), findsOneWidget);
    expect(find.byKey(const Key('defer_shift_remaining_radio')), findsOneWidget);
    expect(find.byKey(const Key('defer_merge_remainder_radio')), findsNothing);
    expect(find.byKey(const Key('defer_advanced_options')), findsOneWidget);

    // 2) Partially paid installment: shows mergeRemainder as first & default option
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: DeferInstallmentDialog(
            entry: entry,
            isPinRequired: false,
            isPartiallyPaid: true,
            paidPiasters: 7000,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('defer_merge_remainder_radio')), findsOneWidget);
    expect(find.byKey(const Key('defer_advanced_options')), findsOneWidget);
  });

  testWidgets('InstallmentDetailScreen keeps 3 primary buttons + PopupMenuButton and applies waiverBehavior automatically', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await autoService.save(
      const InstallmentAutomationSettings(
        waiverBehavior: InstallmentWaiverBehavior.fromLast,
      ),
    );
    final contractId = await seedContract();

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: InstallmentDetailScreen(contractId: contractId),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 3 primary buttons + PopupMenuButton
    expect(find.text('تسجيل دفعة جديدة'), findsOneWidget);
    expect(
      find.byKey(const Key('installment_whatsapp_reminder_btn')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('installment_short_statement_btn')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('installment_more_actions_menu')),
      findsOneWidget,
    );
    // Secondary buttons are moved into PopupMenuButton
    expect(find.text('سداد مبكر / تسوية العقد'), findsNothing);

    // Open PopupMenuButton -> tap 'خصم سماح / جبر'
    await tester.tap(find.byKey(const Key('installment_more_actions_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('خصم سماح / جبر'));
    await tester.pumpAndSettle();

    // Automatic waiver text shown, SegmentedButton hidden until override tapped
    expect(find.textContaining('خصم من آخر قسط للخلف'), findsOneWidget);
    expect(find.byKey(const Key('waiver_mode_selector')), findsNothing);

    await tester.tap(find.byKey(const Key('toggle_waiver_override_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('waiver_mode_selector')), findsOneWidget);
  });

  testWidgets('RecordPaymentScreen hides excess SegmentedButton by default and auto-merges small underpayment remainder', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await autoService.save(
      const InstallmentAutomationSettings(
        excessBehavior: InstallmentExcessBehavior.next,
        underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
        smallRemainderThresholdPiasters: 500, // 5 EGP
      ),
    );
    final contractId = await seedContract(total: 30000, durationMonths: 3); // 100 EGP/month

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: RecordPaymentScreen(contractId: contractId),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1) Enter excess amount: 150 EGP (> 100 EGP due)
    await tester.enterText(find.byType(TextField).first, '150');
    await tester.pumpAndSettle();

    expect(find.textContaining('تلقائياً حسب إعدادات المحل'), findsOneWidget);
    expect(find.byKey(const Key('excess_destination_selector')), findsNothing);

    await tester.tap(find.byKey(const Key('toggle_excess_override_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('excess_destination_selector')), findsOneWidget);

    // 2) Enter underpayment within 5 EGP threshold: 97 EGP (remainder = 3 EGP <= 5 EGP)
    await tester.enterText(find.byType(TextField).first, '97');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('سيتم إقفال القسط وترحيل المتبقي'),
      findsOneWidget,
    );
  });

  test('underpaymentDestination == next persists and buildScheduleWithReschedule supports mergeRemainderIntoNext safely', () async {
    await autoService.save(
      const InstallmentAutomationSettings(
        underpaymentBehavior: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
        underpaymentDestination: InstallmentUnderpaymentDestination.next,
        smallRemainderThresholdPiasters: 1000,
      ),
    );
    final reloaded = await InstallmentAutomationSettingsService(db).load();
    expect(
      reloaded.underpaymentDestination,
      InstallmentUnderpaymentDestination.next,
    );

    final start = DateTime(2026, 1, 1);
    final contract = CustomerInstallmentEntity(
      id: 'c_next_merge',
      branchId: 'b1',
      saleId: 's_nm',
      customerId: 'cust_nm',
      totalPiasters: 30000,
      downPaymentPiasters: 0,
      principalPiasters: 30000,
      interestBp: 0,
      monthlyAmountPiasters: 10000,
      remainingPiasters: 21000,
      durationMonths: 3,
      startDate: start,
      endDate: DateTime(2026, 4, 1),
      status: 'active',
      createdBy: 'u_auto',
      createdAt: start,
      updatedAt: start,
      deferrals: [
        InstallmentDeferralRecord(
          installmentNumber: 1,
          mode: InstallmentDeferralMode.mergeRemainderIntoNext,
          reason: 'ترحيل فكة للقسط التالي',
          deferredAt: DateTime(2026, 2, 1),
          originalDueDate: DateTime(2026, 2, 1),
          newDueDate: DateTime(2026, 3, 1),
          paidBeforeDeferralPiasters: 9000,
        ),
      ],
    );
    final payments = [
      InstallmentPaymentEntity(
        id: 'p1',
        branchId: 'b1',
        customerInstallmentId: 'c_next_merge',
        amountPiasters: 9000,
        paymentMethod: 'cash',
        paidAt: DateTime(2026, 2, 1),
        recordedBy: 'u_auto',
        createdAt: DateTime(2026, 2, 1),
        updatedAt: DateTime(2026, 2, 1),
      ),
    ];

    final built = InstallmentCalculator.buildScheduleWithReschedule(
      contract: contract,
      payments: payments,
    );
    expect(built.schedule.length, 3);
    expect(built.schedule[0].amountPiasters, 9000);
    expect(built.allocations[0].isPaid, isTrue);
    // Remainder 1,000 merged into installment #2 (NOT #3!)
    expect(built.schedule[1].amountPiasters, 11000);
    expect(built.schedule[2].amountPiasters, 10000);

    // Safe handling when mergeRemainderIntoNext is applied on the LAST installment
    final onLastContract = contract.copyWith(
      remainingPiasters: 30000,
      deferrals: [
        InstallmentDeferralRecord(
          installmentNumber: 3,
          mode: InstallmentDeferralMode.mergeRemainderIntoNext,
          reason: 'ترحيل على الأخير',
          deferredAt: DateTime(2026, 4, 1),
          originalDueDate: DateTime(2026, 4, 1),
          newDueDate: DateTime(2026, 5, 1),
          paidBeforeDeferralPiasters: 8000,
        ),
      ],
    );
    final builtOnLast = InstallmentCalculator.buildScheduleWithReschedule(
      contract: onLastContract,
      payments: const [],
    );
    expect(builtOnLast.schedule.length, 4);
    expect(builtOnLast.schedule[2].amountPiasters, 8000);
    expect(builtOnLast.schedule[3].amountPiasters, 2000);
  });

  test(
    'applyAutomationPolicyToExistingContracts closes partial installments and merges to last vs next',
    () async {
      // Seed 4-installment contract (1,010 EGP x 4 = 4,040 EGP) with 2 partial payments (1,000 + 1,000 -> 20 EGP shortfall)
      final idLast = await seedContract(
        saleId: 's_apply_last',
        total: 404000,
        durationMonths: 4,
      );
      await facade.recordPayment(
        contractId: idLast,
        amountPiasters: 100000,
        paymentMethod: 'cash',
        pin: '1234',
        paidAt: DateTime(2026, 11, 1),
      );
      await facade.recordPayment(
        contractId: idLast,
        amountPiasters: 100000,
        paymentMethod: 'cash',
        notes: '[EXCESS_TO_NEXT]',
        pin: '1234',
        paidAt: DateTime(2026, 12, 1),
      );

      // 1) keepOpen returns 0 and leaves open
      final keepCount = await facade.applyAutomationPolicyToExistingContracts(
        const InstallmentAutomationSettings(
          underpaymentBehavior: InstallmentUnderpaymentBehavior.keepOpen,
          smallRemainderThresholdPiasters: 10000,
        ),
      );
      expect(keepCount, 0);

      // 2) mergeSmallRemainder with underpaymentDestination = last closes & merges 20 EGP to #4
      final mergedLast = await facade.applyAutomationPolicyToExistingContracts(
        const InstallmentAutomationSettings(
          underpaymentBehavior:
              InstallmentUnderpaymentBehavior.mergeSmallRemainder,
          underpaymentDestination: InstallmentUnderpaymentDestination.last,
          smallRemainderThresholdPiasters: 10000, // 100 EGP
        ),
      );
      expect(mergedLast, 1);

      final contractAfterLast =
          (await facade.getContract(idLast)).getOrElse(() => throw 'missing');
      final paymentsAfterLast =
          (await facade.listPayments(idLast)).getOrElse(() => const []);
      final schedLast = InstallmentCalculator.buildScheduleWithReschedule(
        contract: contractAfterLast,
        payments: paymentsAfterLast,
      );
      expect(schedLast.allocations[0].isPaid, isTrue);
      expect(schedLast.allocations[1].isPaid, isTrue);
      expect(schedLast.schedule[2].amountPiasters, 101000);
      expect(schedLast.schedule[3].amountPiasters, 103000); // +20 EGP on #4

      // Mark idLast completed so next test only touches idNext cleanly
      await (db.update(db.customerInstallments)
            ..where((t) => t.id.equals(idLast)))
          .write(const CustomerInstallmentsCompanion(status: Value('completed')));

      // 3) mergeSmallRemainder with underpaymentDestination = next merges 20 EGP to #3 (not #4)
      final now2 = DateTime(2026, 10, 2);
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 's_apply_next',
              branchId: 'b1',
              shortRef: 'SAUTO2',
              cashierId: 'u_auto',
              subtotal: 404000,
              discountType: 'none',
              total: 404000,
              paymentMethod: 'installment',
              date: now2,
              createdAt: now2,
              updatedAt: now2,
            ),
          );
      final idNext = (await facade.createContract(
        saleId: 's_apply_next',
        customerId: 'c_auto',
        totalPiasters: 404000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: now2,
        firstDueDate: now2.add(const Duration(days: 30)),
        pin: '1234',
      ))
          .getOrElse(() => throw StateError('failed'))
          .id;
      await facade.recordPayment(
        contractId: idNext,
        amountPiasters: 100000,
        paymentMethod: 'cash',
        pin: '1234',
        paidAt: DateTime(2026, 11, 2),
      );
      await facade.recordPayment(
        contractId: idNext,
        amountPiasters: 100000,
        paymentMethod: 'cash',
        notes: '[EXCESS_TO_NEXT]',
        pin: '1234',
        paidAt: DateTime(2026, 12, 2),
      );

      final mergedNext = await facade.applyAutomationPolicyToExistingContracts(
        const InstallmentAutomationSettings(
          underpaymentBehavior:
              InstallmentUnderpaymentBehavior.mergeSmallRemainder,
          underpaymentDestination: InstallmentUnderpaymentDestination.next,
          smallRemainderThresholdPiasters: 10000,
        ),
      );
      expect(mergedNext, 1);

      final contractAfterNext =
          (await facade.getContract(idNext)).getOrElse(() => throw 'missing');
      final paymentsAfterNext =
          (await facade.listPayments(idNext)).getOrElse(() => const []);
      final schedNext = InstallmentCalculator.buildScheduleWithReschedule(
        contract: contractAfterNext,
        payments: paymentsAfterNext,
      );
      expect(schedNext.allocations[0].isPaid, isTrue);
      expect(schedNext.allocations[1].isPaid, isTrue);
      expect(schedNext.schedule[2].amountPiasters, 103000); // +20 EGP on #3
      expect(schedNext.schedule[3].amountPiasters, 101000); // #4 untouched
    },
  );
}
