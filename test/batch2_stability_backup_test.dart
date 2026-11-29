import 'dart:convert';
import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/database/branch_provider.dart';
import 'package:clothes_erp/core/database/tx_writer.dart';
import 'package:clothes_erp/core/features/feature_gate.dart';
import 'package:clothes_erp/core/services/crash_logger_service.dart';
import 'package:clothes_erp/core/services/database_reset_service.dart';
import 'package:clothes_erp/core/services/local_backup_service.dart';
import 'package:clothes_erp/core/utils/quantity_guard.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/installments/data/repositories/installments_facade_impl.dart';
import 'package:clothes_erp/features/installments/data/services/manager_pin_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

class _StubBranchProvider implements BranchProvider {
  @override
  Future<String> getBranchId() async => 'branch-1';
}

class _StubAuthLocalDataSource implements AuthLocalDataSource {
  @override
  Future<UserModel?> getCachedUser() async => UserModel(
        id: 'admin-1',
        name: 'Admin',
        email: 'admin@test.local',
        role: 'admin',
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Batch 2: appMeta JSON protection, idempotency pruning, crash logs & quantity guard', () {
    late AppDatabase db;
    late InstallmentsFacadeImpl facade;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final txWriter = TxWriter(db);
      final branchProvider = _StubBranchProvider();
      final auth = _StubAuthLocalDataSource();
      final featureGate = FeatureGate(db, auth, txWriter, branchProvider);
      await featureGate.setFeatureEnabled(
        FeatureKeys.installments,
        true,
        userId: 'admin-1',
      );
      final pinService = ManagerPinService(
        db,
        txWriter,
        branchProvider,
        auth,
        featureGate,
      );
      facade = InstallmentsFacadeImpl(
        db,
        txWriter,
        branchProvider,
        auth,
        featureGate,
        pinService,
      );

      final now = DateTime.now();
      await db.into(db.customers).insert(CustomersCompanion.insert(
            id: 'cust-1',
            branchId: 'branch-1',
            name: 'عميل تقسيط',
            phone: '01012345678',
            createdAt: now,
            updatedAt: now,
          ));
      await db.into(db.sales).insert(SalesCompanion.insert(
            id: 'sale-1',
            branchId: 'branch-1',
            shortRef: 'INV-1',
            date: now,
            discountType: 'none',
            subtotal: 100000,
            total: 100000,
            paymentMethod: 'installment',
            cashierId: 'admin-1',
            createdAt: now,
            updatedAt: now,
          ));
      await db.into(db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: 'inst-1',
              branchId: 'branch-1',
              saleId: 'sale-1',
              customerId: 'cust-1',
              totalPiasters: 100000,
              principalPiasters: 100000,
              interestBp: 0,
              monthlyAmountPiasters: 25000,
              remainingPiasters: 100000,
              durationMonths: 4,
              startDate: now,
              endDate: now.add(const Duration(days: 120)),
              createdBy: 'admin-1',
              createdAt: now,
              updatedAt: now,
            ),
          );
    });

    tearDown(() async {
      await db.close();
    });

    test('writes schema version v:1 to appMeta promissory notes and supports legacy records', () async {
      final markRes = await facade.markPromissoryNoteDelivered(
        contractId: 'inst-1',
        delivered: true,
        deliveredAt: DateTime(2026, 11, 29),
      );
      expect(markRes.isRight(), isTrue);

      final row = await (db.select(db.appMeta)
            ..where((t) => t.key.equals('installment_promissory_notes')))
          .getSingle();
      final decoded = jsonDecode(row.value) as Map<String, dynamic>;
      expect(decoded['v'], 1);
      expect((decoded['inst-1'] as Map)['delivered'], isTrue);

      // Legacy map without "v" still loads without warning
      await db.into(db.appMeta).insertOnConflictUpdate(
            AppMetaCompanion.insert(
              key: 'installment_promissory_notes',
              value: jsonEncode({
                'inst-1': {'secondaryPhone': '01222222222', 'delivered': true}
              }),
              updatedAt: DateTime.now(),
            ),
          );
      final res = await facade.listContracts();
      expect(res.isRight(), isTrue);
      expect(facade.lastMetaWarning, isNull);
      final contract = res.getOrElse(() => []).first;
      expect(contract.secondaryPhone, '01222222222');
      expect(contract.promissoryNoteDelivered, isTrue);
    });

    test('corrupted appMeta JSON does not crash listContracts and sets manager warning', () async {
      await db.into(db.appMeta).insertOnConflictUpdate(
            AppMetaCompanion.insert(
              key: 'installment_promissory_notes',
              value: '{corrupted_json_!!!',
              updatedAt: DateTime.now(),
            ),
          );

      final res = await facade.listContracts();
      expect(res.isRight(), isTrue);
      expect(res.getOrElse(() => []).length, 1);
      expect(facade.lastMetaWarning, isNotNull);
      expect(facade.lastMetaWarning, contains('appMeta'));
    });

    test('pruneOldIdempotencyKeys deletes keys older than 7 days and keeps recent/other keys', () async {
      final now = DateTime(2026, 11, 29, 12, 0);
      await db.into(db.appMeta).insert(AppMetaCompanion.insert(
            key: 'idempotency.tx.old-1',
            value: '{"done":true}',
            updatedAt: now.subtract(const Duration(days: 8)),
          ));
      await db.into(db.appMeta).insert(AppMetaCompanion.insert(
            key: 'idempotency.tx.recent-1',
            value: '{"done":true}',
            updatedAt: now.subtract(const Duration(days: 2)),
          ));
      await db.into(db.appMeta).insert(AppMetaCompanion.insert(
            key: 'setup.completed',
            value: '1',
            updatedAt: now.subtract(const Duration(days: 30)),
          ));

      final deletedCount = await pruneOldIdempotencyKeys(db, now: now);
      expect(deletedCount, 1);

      final remaining = await db.select(db.appMeta).get();
      final keys = remaining.map((r) => r.key).toSet();
      expect(keys, isNot(contains('idempotency.tx.old-1')));
      expect(keys, contains('idempotency.tx.recent-1'));
      expect(keys, contains('setup.completed'));
    });

    test('CrashLoggerService.pruneOldLogs removes crash entries older than 30 days', () async {
      final tempDir = await Directory.systemTemp.createTemp('crash_prune_test_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final logFile = File('${tempDir.path}${Platform.pathSeparator}crash_logs.txt');
      final now = DateTime(2026, 11, 29, 12, 0);
      final fmt = DateFormat('yyyy-MM-dd HH:mm:ss');
      final oldDate = fmt.format(now.subtract(const Duration(days: 45)));
      final recentDate = fmt.format(now.subtract(const Duration(days: 5)));
      const delim = '================================================================================';
      await logFile.writeAsString(
        'التاريخ والوقت: $oldDate\nالخطأ: old error\n$delim\n'
        'التاريخ والوقت: $recentDate\nالخطأ: recent error\n$delim\n',
      );

      final removed = await CrashLoggerService.pruneOldLogs(
        overrideMasterFile: logFile,
        now: now,
      );
      expect(removed, 1);
      final contents = await logFile.readAsString();
      expect(contents, isNot(contains('old error')));
      expect(contents, contains('recent error'));
    });

    test('QuantityGuard rejects quantities >= 100000 and allows < 100000', () {
      expect(QuantityGuard.isLikelyBarcodeQuantity(100000), isTrue);
      expect(QuantityGuard.isLikelyBarcodeQuantity(6221000000001), isTrue);
      expect(QuantityGuard.isLikelyBarcodeQuantity(99999), isFalse);
      expect(QuantityGuard.isLikelyBarcodeQuantity(1), isFalse);
    });

    test('DatabaseResetService purgeTestData & fullFactoryReset clear stale metadata and catalog', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tempDir = await Directory.systemTemp.createTemp('reset_test_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final featureGate = FeatureGate(
        db,
        _StubAuthLocalDataSource(),
        TxWriter(db),
        _StubBranchProvider(),
      );
      final backupSvc = LocalBackupService(
        db,
        featureGate,
        defaultBackupDirProvider: () async => tempDir,
      );
      final resetSvc = DatabaseResetService(db, backupSvc);

      final now = DateTime.now();
      await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              id: 'cat-1',
              branchId: 'branch-1',
              name: 'ملابس',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'installment_promissory_notes',
              value: '{"c1":{"v":1}}',
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'installments.plans_meta',
              value: '{"p1":{"intervalDays":7}}',
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'idempotency.tx.op1',
              value: '{"saleId":"s1"}',
              updatedAt: now,
            ),
          );
      await db.into(db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'license.key',
              value: 'VALID-KEY',
              updatedAt: now,
            ),
          );

      // Level 1: purgeTestData keeps catalog & plans_meta, clears promissory_notes & idempotency
      await resetSvc.purgeTestData(userId: 'admin', resetStock: false);
      expect((await db.select(db.categories).get()).length, 1);
      final afterPurgeMeta = await db.select(db.appMeta).get();
      expect(afterPurgeMeta.any((r) => r.key == 'installment_promissory_notes'), isFalse);
      expect(afterPurgeMeta.any((r) => r.key == 'idempotency.tx.op1'), isFalse);
      expect(afterPurgeMeta.any((r) => r.key == 'installments.plans_meta'), isTrue);
      expect(afterPurgeMeta.any((r) => r.key == 'license.key'), isTrue);

      // Level 2: fullFactoryReset wipes catalog and plans_meta too, while keeping license
      await resetSvc.fullFactoryReset(userId: 'admin');
      expect((await db.select(db.categories).get()), isEmpty);
      final afterFullMeta = await db.select(db.appMeta).get();
      expect(afterFullMeta.any((r) => r.key == 'installments.plans_meta'), isFalse);
      expect(afterFullMeta.any((r) => r.key == 'license.key'), isTrue);
    });
  });
}
