import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/entities/installment_payment_entity.dart';
import 'package:clothes_erp/features/installments/domain/services/customer_credit_score.dart';
import 'package:clothes_erp/features/installments/domain/services/installment_calculator.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAuthDataSource implements AuthLocalDataSource {
  UserModel? _user;
  void setUser(UserModel? u) => _user = u;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

CustomerInstallmentEntity _makeContract({
  String id = 'c1',
  String status = 'active',
  int totalPiasters = 40000,
  int remainingPiasters = 40000,
  int durationMonths = 4,
  DateTime? startDate,
}) {
  final start = startDate ?? DateTime(2026, 1, 1);
  return CustomerInstallmentEntity(
    id: id,
    branchId: 'b1',
    saleId: 's_$id',
    customerId: 'cust1',
    totalPiasters: totalPiasters,
    downPaymentPiasters: 0,
    principalPiasters: totalPiasters,
    interestBp: 0,
    monthlyAmountPiasters: totalPiasters ~/ durationMonths,
    remainingPiasters: remainingPiasters,
    durationMonths: durationMonths,
    startDate: start,
    endDate: DateTime(2026, 5, 1),
    status: status,
    createdBy: 'u1',
    createdAt: start,
    updatedAt: start,
  );
}

InstallmentPaymentEntity _makePayment({
  required String id,
  required String contractId,
  required int amountPiasters,
  required DateTime paidAt,
}) {
  return InstallmentPaymentEntity(
    id: id,
    branchId: 'b1',
    customerInstallmentId: contractId,
    amountPiasters: amountPiasters,
    paymentMethod: 'cash',
    paidAt: paidAt,
    recordedBy: 'u1',
    createdAt: paidAt,
    updatedAt: paidAt,
  );
}

void main() {
  group('CustomerCreditScore.evaluate', () {
    test('returns newCustomer when contracts list is empty', () {
      final res = CustomerCreditScore.evaluate(
        contracts: const [],
        paymentsByContract: const {},
      );
      expect(res.tier, CustomerCreditTier.newCustomer);
      expect(res.badgeLabel, 'عميل جديد');
      expect(res.reasonSummary, 'أول تعامل تقسيط لهذا العميل');
    });

    test('returns reliable when payments are on time and nothing is overdue', () {
      final c = _makeContract(remainingPiasters: 30000);
      final p1 = _makePayment(
        id: 'p1',
        contractId: c.id,
        amountPiasters: 10000,
        paidAt: DateTime(2026, 2, 1), // exact due date
      );
      final res = CustomerCreditScore.evaluate(
        contracts: [c],
        paymentsByContract: {c.id: [p1]},
        now: DateTime(2026, 2, 15),
      );
      expect(res.tier, CustomerCreditTier.reliable);
      expect(res.badgeLabel, 'عميل ملتزم');
      expect(res.reasonSummary, 'منتظم في السداد بدون متأخرات حالية');
    });

    test('returns occasionalDelay when current overdue < 15 days or past delay > 3 days', () {
      final c = _makeContract(remainingPiasters: 40000);
      // 10 days overdue on first installment (due 2026-02-01, now 2026-02-11)
      final currentLate = CustomerCreditScore.evaluate(
        contracts: [c],
        paymentsByContract: const {},
        now: DateTime(2026, 2, 11),
      );
      expect(currentLate.tier, CustomerCreditTier.occasionalDelay);
      expect(currentLate.badgeLabel, 'يتأخر أحياناً');
      expect(currentLate.maxOverdueDays, 10);
      expect(currentLate.currentOverdueAmountPiasters, 10000);
      expect(currentLate.reasonSummary, contains('10 يوم'));

      // Past payment delayed 6 days, but currently caught up
      final completed = _makeContract(
        id: 'c_hist',
        status: 'completed',
        totalPiasters: 10000,
        remainingPiasters: 0,
        durationMonths: 1,
      );
      final latePay = _makePayment(
        id: 'p_late',
        contractId: completed.id,
        amountPiasters: 10000,
        paidAt: DateTime(2026, 2, 7), // 6 days after 2026-02-01
      );
      final histLate = CustomerCreditScore.evaluate(
        contracts: [completed],
        paymentsByContract: {completed.id: [latePay]},
        now: DateTime(2026, 2, 20),
      );
      expect(histLate.tier, CustomerCreditTier.occasionalDelay);
      expect(histLate.badgeLabel, 'يتأخر أحياناً');
      expect(histLate.maxOverdueDays, 6);
      expect(histLate.reasonSummary, contains('6 يوم'));
    });

    test('returns highRisk when current overdue >= 15 days or bad legal/written-off status', () {
      final c = _makeContract(remainingPiasters: 40000);
      // 20 days overdue (due 2026-02-01, now 2026-02-21)
      final overdueHigh = CustomerCreditScore.evaluate(
        contracts: [c],
        paymentsByContract: const {},
        now: DateTime(2026, 2, 21),
      );
      expect(overdueHigh.tier, CustomerCreditTier.highRisk);
      expect(overdueHigh.badgeLabel, 'تنبيه تعثر');
      expect(overdueHigh.maxOverdueDays, 20);
      expect(overdueHigh.currentOverdueAmountPiasters, 10000);
      expect(overdueHigh.reasonSummary, contains('20 يوم'));
      expect(overdueHigh.reasonSummary, contains('100.00 ج.م'));

      // Legal case / written off status
      final legal = _makeContract(id: 'c_legal', status: 'legal_case');
      final legalRisk = CustomerCreditScore.evaluate(
        contracts: [legal],
        paymentsByContract: const {},
        now: DateTime(2026, 1, 15),
      );
      expect(legalRisk.tier, CustomerCreditTier.highRisk);
      expect(legalRisk.badgeLabel, 'تنبيه تعثر');
      expect(legalRisk.reasonSummary, contains('إجراء قانوني'));
    });
  });

  group('InstallmentsFacade.getCustomerCreditAssessment (SQLite)', () {
    late AppDatabase db;
    late InstallmentsFacadeImpl facade;
    late _FakeAuthDataSource auth;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      auth = _FakeAuthDataSource()
        ..setUser(
          UserModel(
            id: 'u1',
            name: 'المدير',
            email: 'admin@test.local',
            role: 'admin',
            isActive: true,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
      await db.into(db.customers).insert(
            CustomersCompanion.insert(
              id: 'cust_credit',
              branchId: 'b1',
              name: 'عميل تقييم',
              phone: '01000000001',
              createdAt: DateTime(2026, 1, 1),
              updatedAt: DateTime(2026, 1, 1),
            ),
          );
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              id: 'sale_credit',
              branchId: 'b1',
              shortRef: 'CR01',
              cashierId: 'u1',
              subtotal: 40000,
              discountType: 'none',
              total: 40000,
              paymentMethod: 'installment',
              date: DateTime(2026, 1, 1),
              createdAt: DateTime(2026, 1, 1),
              updatedAt: DateTime(2026, 1, 1),
            ),
          );
      final branch = BranchProvider(db);
      final tx = TxWriter(db);
      final gate = FeatureGate(db, auth, tx, branch);
      await gate.setFeatureEnabled(FeatureKeys.installments, true, userId: 'u1');
      final pinService = ManagerPinService(db, tx, branch, auth, gate);
      await pinService.setPin(pin: '1234', userId: 'u1');
      facade = InstallmentsFacadeImpl(db, tx, branch, auth, gate, pinService);
    });

    tearDown(() async => db.close());

    test('evaluates customer from SQLite contracts and payments accurately', () async {
      // No contracts yet -> newCustomer
      final initial = await facade.getCustomerCreditAssessment('cust_credit');
      expect(
        initial.getOrElse(() => throw StateError('init')).tier,
        CustomerCreditTier.newCustomer,
      );

      // Create contract starting 2026-01-01 (1st due 2026-02-01)
      final created = await facade.createContract(
        saleId: 'sale_credit',
        customerId: 'cust_credit',
        totalPiasters: 40000,
        downPaymentPiasters: 0,
        interestBp: 0,
        interestModel: InstallmentInterestModel.fixed,
        durationMonths: 4,
        startDate: DateTime(2026, 1, 1),
        pin: '1234',
      );
      final c = created.getOrElse(() => throw StateError('create'));

      // Pay #1 on time
      await facade.recordPayment(
        contractId: c.id,
        amountPiasters: 10000,
        paymentMethod: 'cash',
        paidAt: DateTime(2026, 2, 1),
        pin: '1234',
      );

      // On 2026-02-15 -> reliable
      final midRes = await facade.getCustomerCreditAssessment(
        'cust_credit',
        now: DateTime(2026, 2, 15),
      );
      expect(
        midRes.getOrElse(() => throw StateError('mid')).tier,
        CustomerCreditTier.reliable,
      );

      // On 2026-03-20 (#2 due 2026-03-01, 19 days overdue) -> highRisk
      final lateRes = await facade.getCustomerCreditAssessment(
        'cust_credit',
        now: DateTime(2026, 3, 20),
      );
      final late = lateRes.getOrElse(() => throw StateError('late'));
      expect(late.tier, CustomerCreditTier.highRisk);
      expect(late.maxOverdueDays, 19);
      expect(late.currentOverdueAmountPiasters, 10000);
    });
  });
}
