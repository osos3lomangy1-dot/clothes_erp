import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/domain/models/cashier_permissions_config.dart';
import 'package:clothes_erp/features/auth/services/cashier_permissions_service.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _SwitchableAuth implements AuthLocalDataSource {
  UserModel _user = UserModel(
    id: 'admin-sec',
    name: 'مدير الأمان',
    email: 'admin@bay3ah.local',
    role: 'admin',
    isActive: true,
    createdAt: DateTime(2026, 1, 1),
  );

  void setRole(String role) {
    _user = UserModel(
      id: role == 'admin' ? 'admin-sec' : 'cashier-sec',
      name: role == 'admin' ? 'مدير الأمان' : 'كاشير الأمان',
      email: '$role@bay3ah.local',
      role: role,
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
    );
  }

  @override
  Future<UserModel?> getCachedUser() async => _user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late _SwitchableAuth auth;
  late TxWriter tx;
  late BranchProvider bp;
  late FeatureGate gate;
  late ManagerPinService pinService;
  late InstallmentsFacadeImpl facade;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    auth = _SwitchableAuth();
    tx = TxWriter(db);
    bp = BranchProvider(db);
    gate = FeatureGate(db, auth, tx, bp);
    pinService = ManagerPinService(db, tx, bp, auth, gate);
    facade = InstallmentsFacadeImpl(db, tx, bp, auth, gate, pinService);
  });

  tearDown(() async {
    await db.close();
  });

  group('ManagerPinService Security & Lockout', () {
    test('locks for 2 minutes after 8 failed attempts, rejects correct PIN during lockout, and unlocks after expiry', () async {
      final setRes = await pinService.setPin(pin: '4321', userId: 'admin-sec');
      expect(setRes.isRight(), isTrue);

      final t0 = DateTime(2026, 12, 1, 12, 0, 0);

      // Attempts 1..7 fail without lockout
      for (var i = 1; i < ManagerPinService.maxAttempts; i++) {
        final r = await pinService.verifyPin(
          pin: '0000',
          operation: 'test_op',
          now: t0.add(Duration(seconds: i)),
        );
        expect(r.ok, isFalse);
        expect(r.locked, isFalse);
      }

      // Attempt 8 triggers 2-minute lockout
      final lockRes = await pinService.verifyPin(
        pin: '0000',
        operation: 'test_op',
        now: t0.add(const Duration(seconds: 8)),
      );
      expect(lockRes.ok, isFalse);
      expect(lockRes.locked, isTrue);

      // Even the CORRECT PIN is rejected during the 2-minute lockout window
      final duringLock = await pinService.verifyPin(
        pin: '4321',
        operation: 'test_op',
        now: t0.add(const Duration(minutes: 1)),
      );
      expect(duringLock.ok, isFalse);
      expect(duringLock.locked, isTrue);

      // After 2 minutes have elapsed, the correct PIN succeeds and unlocks
      final afterLock = await pinService.verifyPin(
        pin: '4321',
        operation: 'test_op',
        now: t0.add(const Duration(minutes: 2, seconds: 10)),
      );
      expect(afterLock.ok, isTrue);
      expect(afterLock.locked, isFalse);
    });

    test('allows operation when PIN requirement is disabled (!required)', () async {
      await pinService.setPin(pin: '4321', userId: 'admin-sec');
      await pinService.setPinRequired(required: false, userId: 'admin-sec');
      expect(await pinService.isPinRequired(), isFalse);

      final res = await pinService.verifyPin(
        pin: '',
        operation: 'test_op',
      );
      expect(res.ok, isTrue);
    });
  });

  group('Role, FeatureGate & Cashier Permissions', () {
    test('blocks disabled features and cashier-restricted admin operations', () async {
      // Feature disabled -> FeatureDisabledFailure
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        false,
        userId: 'admin-sec',
      );
      final disabledRes = await facade.createPlan(
        name: 'خطة محظورة',
        durationMonths: 6,
        downPaymentPiasters: 0,
        interestBp: 0,
      );
      expect(disabledRes.isLeft(), isTrue);
      disabledRes.fold(
        (f) => expect(f, isA<FeatureDisabledFailure>()),
        (_) => fail('Expected FeatureDisabledFailure'),
      );

      // Enable feature, switch to cashier -> blocked from admin-only actions
      await gate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-sec',
      );
      auth.setRole('cashier');
      expect(await gate.isCurrentUserAdmin(), isFalse);

      final cashierPlanRes = await facade.createPlan(
        name: 'خطة كاشير',
        durationMonths: 6,
        downPaymentPiasters: 0,
        interestBp: 0,
      );
      expect(cashierPlanRes.isLeft(), isTrue);
      cashierPlanRes.fold(
        (f) => expect(f, isA<AuthFailure>()),
        (_) => fail('Expected AuthFailure for cashier'),
      );

      final cashierSetPin = await pinService.setPin(
        pin: '9999',
        userId: 'cashier-sec',
      );
      expect(cashierSetPin.isLeft(), isTrue);

      // CashierPermissionsService persists strict restrictions
      auth.setRole('admin');
      await CashierPermissionsService.save(
        gate,
        const CashierPermissionsConfig(
          allowCreditSale: false,
          allowInstallments: false,
          allowCashExpenses: false,
          allowManualDiscount: false,
        ),
        userId: 'admin-sec',
      );
      await CashierPermissionsService.loadFromFeatureGate(gate);
      final loaded = CashierPermissionsService.notifier.value;
      expect(loaded.allowCreditSale, isFalse);
      expect(loaded.allowInstallments, isFalse);
      expect(loaded.allowCashExpenses, isFalse);
      expect(loaded.allowManualDiscount, isFalse);
    });
  });
}
