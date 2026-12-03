import 'dart:convert';

import 'package:dartz/dartz.dart';
import 'package:drift/drift.dart';
import 'package:injectable/injectable.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/database/branch_provider.dart';
import '../../../../core/database/tx_writer.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/services/crash_logger_service.dart';
import '../../../../core/utils/logging.dart';
import '../../../auth/data/datasources/auth_local_data_source.dart';
import '../../../pos/domain/entities/payment_split.dart';
import '../services/installment_automation_settings_service.dart';
import '../services/manager_pin_service.dart';
import '../../domain/entities/bulk_installment_payment_result.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/entities/customer_installments_summary.dart';
import '../../domain/entities/early_settlement_outcome.dart';
import '../../domain/entities/installment_payment_entity.dart';
import '../../domain/entities/installment_plan_entity.dart';
import '../../domain/entities/installment_schedule_entry.dart';
import '../../domain/entities/installment_summary.dart';
import '../../domain/services/customer_credit_score.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/installment_calculator.dart';

@LazySingleton(as: InstallmentsFacade)
class InstallmentsFacadeImpl
    implements InstallmentsFacade, InstallmentsMetaWarningSource {
  final AppDatabase _db;
  final TxWriter _txWriter;
  final BranchProvider _branchProvider;
  final AuthLocalDataSource _auth;
  final FeatureGate _featureGate;
  final ManagerPinService _pinService;

  InstallmentsFacadeImpl(
    this._db,
    this._txWriter,
    this._branchProvider,
    this._auth,
    this._featureGate,
    this._pinService,
  );

  // ---------------------------------------------------------------------------
  // Plans
  // ---------------------------------------------------------------------------

  static const _planIntervalsStorageKey = 'installments.plan_intervals';

  Future<Map<String, int>> _loadPlanIntervals() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(_planIntervalsStorageKey)))
        .getSingleOrNull();
    if (row == null || row.value.isEmpty) return {};
    try {
      final decoded = jsonDecode(row.value) as Map<String, dynamic>;
      return decoded.map(
        (k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> _savePlanInterval(String planId, int intervalDays) async {
    final map = await _loadPlanIntervals();
    map[planId] = intervalDays < 0 ? 0 : intervalDays;
    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: _planIntervalsStorageKey,
            value: jsonEncode(map),
            updatedAt: DateTime.now(),
          ),
        );
  }

  @override
  Future<Either<Failure, InstallmentPlanEntity>> createPlan({
    required String name,
    String? description,
    required int durationMonths,
    int intervalDays = 0,
    required int downPaymentPiasters,
    required int interestBp,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    if (!await _featureGate.isCurrentUserAdmin()) {
      return const Left(AuthFailure('غير مصرح: إدارة خطط التقسيط متاحة للمدير فقط'));
    }
    if (name.trim().isEmpty) {
      return const Left(ServerFailure('اسم الخطة مطلوب'));
    }
    if (durationMonths < 1 || durationMonths > 120) {
      return const Left(ServerFailure('مدة الخطة يجب أن تكون بين شهر و 120 شهراً'));
    }
    if (downPaymentPiasters < 0) {
      return const Left(ServerFailure('الدفعة المقدمة لا يمكن أن تكون سالبة'));
    }
    if (interestBp < 0 || interestBp > 10000) {
      return const Left(ServerFailure('نسبة التقسيط غير صالحة'));
    }

    final planId = const Uuid().v4();
    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';
    final now = DateTime.now();

    final plan = InstallmentPlanEntity(
      id: planId,
      branchId: branchId,
      name: name.trim(),
      description: description,
      durationMonths: durationMonths,
      intervalDays: intervalDays < 0 ? 0 : intervalDays,
      downPaymentPiasters: downPaymentPiasters,
      interestBp: interestBp,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    );

    await _txWriter.write(
      writeFn: () async {
        await _db.into(_db.installmentPlans).insert(
          InstallmentPlansCompanion.insert(
            id: planId,
            branchId: branchId,
            name: name.trim(),
            description: Value(description),
            durationMonths: durationMonths,
            downPaymentPiasters: Value(downPaymentPiasters),
            interestBp: Value(interestBp),
            isActive: const Value(true),
            createdAt: now,
            updatedAt: now,
          ),
        );
        if (intervalDays > 0) {
          await _savePlanInterval(planId, intervalDays);
        }
      },
      branchId: branchId,
      entity: 'installment_plans',
      entityId: planId,
      operation: 'create',
      userId: userId,
      oldValue: null,
      newValue: 'active',
      auditAction: 'installment_plan_created',
      payload: jsonEncode({
        'id': planId,
        'name': name.trim(),
        'durationMonths': durationMonths,
        'downPaymentPiasters': downPaymentPiasters,
        'interestBp': interestBp,
      }),
    );

    return Right(plan);
  }

  @override
  Future<Either<Failure, List<InstallmentPlanEntity>>> listPlans() async {
    final rows = await (_db.select(_db.installmentPlans)
      ..where((t) => t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
      .get();
    final intervals = await _loadPlanIntervals();
    return Right(rows.map((r) => _mapPlan(r, intervals)).toList());
  }

  @override
  Future<Either<Failure, Unit>> updatePlan(InstallmentPlanEntity plan) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    if (!await _featureGate.isCurrentUserAdmin()) {
      return const Left(AuthFailure('غير مصرح: تعديل خطط التقسيط متاح للمدير فقط'));
    }
    if (plan.name.trim().isEmpty) {
      return const Left(ServerFailure('اسم الخطة مطلوب'));
    }
    if (plan.durationMonths < 1 || plan.durationMonths > 120) {
      return const Left(ServerFailure('مدة الخطة يجب أن تكون بين شهر و 120 شهراً'));
    }

    final existing = await (_db.select(_db.installmentPlans)
      ..where((t) => t.id.equals(plan.id) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (existing == null) {
      return const Left(ServerFailure('الخطة غير موجودة'));
    }

    // Check if any contract is linked to this plan
    final linkedContracts = await (_db.select(_db.customerInstallments)
      ..where((t) => t.planId.equals(plan.id) & t.deletedAt.isNull()))
      .get();
    if (linkedContracts.isNotEmpty) {
      return const Left(ServerFailure('لا يمكن تعديل الخطة لوجود عقود مرتبطة بها'));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';
    final now = DateTime.now();

    await _txWriter.write(
      writeFn: () async {
        await (_db.update(_db.installmentPlans)..where((t) => t.id.equals(plan.id))).write(
          InstallmentPlansCompanion(
            name: Value(plan.name.trim()),
            description: Value(plan.description),
            durationMonths: Value(plan.durationMonths),
            downPaymentPiasters: Value(plan.downPaymentPiasters),
            interestBp: Value(plan.interestBp),
            isActive: Value(plan.isActive),
            updatedAt: Value(now),
          ),
        );
        await _savePlanInterval(plan.id, plan.intervalDays);
      },
      branchId: branchId,
      entity: 'installment_plans',
      entityId: plan.id,
      operation: 'update',
      userId: userId,
      oldValue: existing.name,
      newValue: plan.name.trim(),
      auditAction: 'installment_plan_updated',
      payload: jsonEncode({
        'id': plan.id,
        'name': plan.name.trim(),
        'durationMonths': plan.durationMonths,
      }),
    );

    return const Right(unit);
  }

  @override
  Future<Either<Failure, Unit>> deactivatePlan(String planId) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    if (!await _featureGate.isCurrentUserAdmin()) {
      return const Left(AuthFailure('غير مصرح: تعطيل خطط التقسيط متاح للمدير فقط'));
    }

    final existing = await (_db.select(_db.installmentPlans)
      ..where((t) => t.id.equals(planId) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (existing == null) {
      return const Left(ServerFailure('الخطة غير موجودة'));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';
    final now = DateTime.now();

    await _txWriter.write(
      writeFn: () async {
        await (_db.update(_db.installmentPlans)..where((t) => t.id.equals(planId))).write(
          InstallmentPlansCompanion(
            isActive: const Value(false),
            updatedAt: Value(now),
          ),
        );
      },
      branchId: branchId,
      entity: 'installment_plans',
      entityId: planId,
      operation: 'update',
      userId: userId,
      oldValue: 'active',
      newValue: 'inactive',
      auditAction: 'installment_plan_deactivated',
      payload: jsonEncode({'id': planId, 'isActive': false}),
    );

    return const Right(unit);
  }

  // ---------------------------------------------------------------------------
  // Contracts
  // ---------------------------------------------------------------------------

  @override
  Future<Either<Failure, CustomerInstallmentEntity>> createContract({
    required String saleId,
    required String customerId,
    String? planId,
    required int totalPiasters,
    required int downPaymentPiasters,
    required int interestBp,
    required InstallmentInterestModel interestModel,
    required int durationMonths,
    required DateTime startDate,
    required String pin,
    List<PaymentSplit>? downPaymentSplits,
    int intervalDays = 0,
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
    DateTime? firstDueDate,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    // PIN Verification
    final pinResult = await _pinService.verifyPin(pin: pin, operation: 'create_contract');
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    if (totalPiasters <= 0) {
      return const Left(ServerFailure('إجمالي المبلغ يجب أن يكون أكبر من صفر'));
    }
    if (downPaymentPiasters < 0) {
      return const Left(ServerFailure('الدفعة المقدمة لا يمكن أن تكون سالبة'));
    }
    if (downPaymentPiasters >= totalPiasters) {
      return const Left(ServerFailure('الدفعة المقدمة يجب أن تكون أقل من إجمالي المبلغ'));
    }
    if (durationMonths < 1 || durationMonths > 120) {
      return const Left(ServerFailure('مدة العقد يجب أن تكون بين شهر و 120 شهراً'));
    }
    if (interestBp < 0 || interestBp > 10000) {
      return const Left(ServerFailure('نسبة التقسيط غير صالحة'));
    }

    // Verify Sale exists
    final sale = await (_db.select(_db.sales)
      ..where((t) => t.id.equals(saleId) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (sale == null) {
      return const Left(ServerFailure('الفاتورة غير موجودة'));
    }

    // Double-installment prevention (sale already has a contract)
    final existingContract = await (_db.select(_db.customerInstallments)
          ..where((t) => t.saleId.equals(saleId) & t.deletedAt.isNull()))
        .getSingleOrNull();

    if (existingContract != null) {
      return const Left(ValidationFailure('sale_already_has_contract'));
    }

    // Verify Customer exists
    final customer = await (_db.select(_db.customers)
      ..where((t) => t.id.equals(customerId) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (customer == null) {
      return const Left(ServerFailure('العميل غير موجود'));
    }

    // If planId provided, verify it exists and is active
    if (planId != null) {
      final plan = await (_db.select(_db.installmentPlans)
        ..where((t) => t.id.equals(planId) & t.deletedAt.isNull()))
        .getSingleOrNull();
      if (plan == null || !plan.isActive) {
        return const Left(ServerFailure('خطة التقسيط غير صالحة أو غير مفعّلة'));
      }
    }

    // Calculate Schedule & Financials
    final scheduleResult = InstallmentCalculator.calculateSchedule(
      principalPiasters: totalPiasters,
      durationMonths: durationMonths,
      interestModel: interestModel,
      interestValue: interestBp,
      downPaymentPiasters: downPaymentPiasters,
      startDate: startDate,
      intervalDays: intervalDays,
      firstDueDate: firstDueDate,
    );
    if (scheduleResult.isLeft()) {
      return Left(scheduleResult.fold((f) => f, (_) => const ServerFailure('خطأ في حساب جدول الأقساط')));
    }
    final entries = scheduleResult.fold((_) => <InstallmentScheduleEntry>[], (e) => e);

    final financedPrincipal = totalPiasters - downPaymentPiasters;
    final totalInterest = entries.fold<int>(0, (s, e) => s + e.interestComponentPiasters);
    final monthlyAmount = entries.isNotEmpty ? entries.first.amountPiasters : (financedPrincipal ~/ durationMonths);
    final initialRemaining = financedPrincipal + totalInterest;
    final endDate = entries.isNotEmpty
        ? entries.last.dueDate
        : InstallmentCalculator.addInstallmentInterval(
            startDate,
            durationMonths,
            intervalDays: intervalDays,
          );

    final contractId = const Uuid().v4();
    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'unknown';
    final now = DateTime.now();

    final contract = CustomerInstallmentEntity(
      id: contractId,
      branchId: branchId,
      saleId: saleId,
      customerId: customerId,
      planId: planId,
      totalPiasters: totalPiasters,
      downPaymentPiasters: downPaymentPiasters,
      principalPiasters: financedPrincipal,
      interestBp: interestBp,
      monthlyAmountPiasters: monthlyAmount,
      remainingPiasters: initialRemaining,
      durationMonths: durationMonths,
      startDate: startDate,
      endDate: endDate,
      status: 'active',
      createdBy: userId,
      createdAt: now,
      updatedAt: now,
      intervalDays: intervalDays,
      secondaryPhone: secondaryPhone?.trim().isNotEmpty == true ? secondaryPhone!.trim() : null,
      guarantorName: guarantorName?.trim().isNotEmpty == true ? guarantorName!.trim() : null,
      guarantorPhone: guarantorPhone?.trim().isNotEmpty == true ? guarantorPhone!.trim() : null,
    );

    // Atomic transaction: contract + optional down payment
    try {
      await _txWriter.write(
        writeFn: () async {
          await _db.into(_db.customerInstallments).insert(
            CustomerInstallmentsCompanion.insert(
              id: contractId,
              branchId: branchId,
              saleId: saleId,
              customerId: customerId,
              planId: Value(planId),
              totalPiasters: totalPiasters,
              downPaymentPiasters: Value(downPaymentPiasters),
              principalPiasters: financedPrincipal,
              interestBp: interestBp,
              monthlyAmountPiasters: monthlyAmount,
              remainingPiasters: initialRemaining,
              durationMonths: durationMonths,
              startDate: startDate,
              endDate: endDate,
              status: const Value('active'),
              createdBy: userId,
              createdAt: now,
              updatedAt: now,
            ),
          );

          if (downPaymentPiasters > 0) {
            final nowSec = now.millisecondsSinceEpoch ~/ 1000;
            final activeShift = await _getActiveShift();

            final splits = (downPaymentSplits != null && downPaymentSplits.isNotEmpty)
                ? downPaymentSplits
                : [PaymentSplit(method: 'cash', amountPiasters: downPaymentPiasters)];

            for (final split in splits) {
              final spId = const Uuid().v4();
              await _db.into(_db.salePayments).insert(
                SalePaymentsCompanion.insert(
                  id: spId,
                  branchId: branchId,
                  saleId: saleId,
                  method: split.method,
                  amountPiasters: split.amountPiasters,
                  shiftId: Value(activeShift?.id),
                  createdAt: nowSec,
                  updatedAt: nowSec,
                ),
              );

              await _db.into(_db.cashMovements).insert(
                CashMovementsCompanion.insert(
                  id: const Uuid().v4(),
                  branchId: branchId,
                  shiftId: Value(activeShift?.id),
                  type: 'installment_down',
                  method: split.method,
                  direction: 'in',
                  amountPiasters: split.amountPiasters,
                  referenceId: Value(contractId),
                  notes: Value('مقدم عقد تقسيط (${split.method})'),
                  createdAt: nowSec,
                  updatedAt: nowSec,
                ),
              );
            }

            if (downPaymentSplits == null) {
              final paymentId = const Uuid().v4();
              await _db.into(_db.installmentPayments).insert(
                InstallmentPaymentsCompanion.insert(
                  id: paymentId,
                  branchId: branchId,
                  customerInstallmentId: contractId,
                  amountPiasters: downPaymentPiasters,
                  paymentMethod: 'cash',
                  paidAt: now,
                  receiptNumber: const Value('DOWN_PAYMENT'),
                  notes: const Value('دفعة مقدمة عند إنشاء العقد'),
                  recordedBy: userId,
                  createdAt: now,
                  updatedAt: now,
                ),
              );
            }
          }
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'create',
        userId: userId,
        oldValue: null,
        newValue: 'active',
        auditAction: 'installment_contract_created',
        payload: jsonEncode({
          'contractId': contractId,
          'saleId': saleId,
          'customerId': customerId,
          'totalPiasters': totalPiasters,
          'downPaymentPiasters': downPaymentPiasters,
          'principalPiasters': financedPrincipal,
          'interestBp': interestBp,
          'interestModel': interestModel.name,
          'totalInterest': totalInterest,
          'remainingPiasters': initialRemaining,
          'durationMonths': durationMonths,
        }),
      );
      final hasExtraMeta = intervalDays > 0 ||
          firstDueDate != null ||
          (secondaryPhone != null && secondaryPhone.trim().isNotEmpty) ||
          (guarantorName != null && guarantorName.trim().isNotEmpty) ||
          (guarantorPhone != null && guarantorPhone.trim().isNotEmpty);
      if (hasExtraMeta) {
        final notes = await _loadPromissoryNotes();
        notes[contractId] = {
          'delivered': false,
          'deliveredAt': null,
          'hasNote': true,
          if (intervalDays > 0) 'intervalDays': intervalDays,
          if (firstDueDate != null)
            'firstDueDate': firstDueDate.toIso8601String(),
          if (secondaryPhone != null && secondaryPhone.trim().isNotEmpty)
            'secondaryPhone': secondaryPhone.trim(),
          if (guarantorName != null && guarantorName.trim().isNotEmpty)
            'guarantorName': guarantorName.trim(),
          if (guarantorPhone != null && guarantorPhone.trim().isNotEmpty)
            'guarantorPhone': guarantorPhone.trim(),
        };
        await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: _promissoryNotesStorageKey,
            value: jsonEncode(notes),
            updatedAt: now,
          ),
        );
      }
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }

    return Right(contract);
  }

  static const String _promissoryNotesStorageKey = 'installment_promissory_notes';
  static const int _promissoryNotesSchemaVersion = 1;

  String? _lastMetaWarning;

  @override
  String? get lastMetaWarning => _lastMetaWarning;

  Future<Map<String, Map<String, dynamic>>> _loadPromissoryNotes() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(_promissoryNotesStorageKey)))
        .getSingleOrNull();
    if (row == null || row.value.isEmpty) {
      _lastMetaWarning = null;
      return {};
    }
    try {
      final decoded = jsonDecode(row.value);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected JSON object for promissory notes');
      }
      final result = <String, Map<String, dynamic>>{};
      for (final entry in decoded.entries) {
        // Skip schema version key ("v": 1) while preserving backward
        // compatibility with legacy maps that lack a version field.
        if (entry.key == 'v' && entry.value is int) {
          continue;
        }
        if (entry.value is! Map) {
          throw FormatException(
            'Expected JSON object for contract ${entry.key}',
          );
        }
        result[entry.key] = Map<String, dynamic>.from(entry.value as Map);
      }
      _lastMetaWarning = null;
      return result;
    } catch (e, st) {
      Logging.error('تعذر قراءة بيانات إيصالات الأمانة من appMeta: $e');
      try {
        CrashLoggerService.logCrash(
          e,
          st,
          context: 'InstallmentsFacadeImpl._loadPromissoryNotes',
        );
      } catch (_) {}
      _lastMetaWarning =
          'تنبيه: تم اكتشاف تلف في بيانات إيصالات الأمانة والملاحظات الإضافية المحفوظة (appMeta). تم عرض العقود الأساسية بدون تعطل.';
      return {};
    }
  }

  Future<void> _savePromissoryNote(
    String contractId,
    bool delivered,
    DateTime? deliveredAt, {
    bool hasNote = true,
  }) async {
    final notes = await _loadPromissoryNotes();
    final existing = notes[contractId];
    final existingInterval = existing?['intervalDays'];
    final existingReschedule = existing?['reschedule'];
    final existingContractNotes = existing?['contractNotes'];
    final existingDeferrals = existing?['deferrals'];
    final existingSecondaryPhone = existing?['secondaryPhone'];
    final existingGuarantorName = existing?['guarantorName'];
    final existingGuarantorPhone = existing?['guarantorPhone'];
    final existingProductDescription = existing?['productDescription'];
    final existingFirstDueDate = existing?['firstDueDate'];
    final existingStatusOverride = existing?['statusOverride'];
    notes[contractId] = {
      'delivered': delivered,
      'deliveredAt': deliveredAt?.toIso8601String(),
      'hasNote': hasNote,
      'intervalDays': ?existingInterval,
      'reschedule': ?existingReschedule,
      'contractNotes': ?existingContractNotes,
      'deferrals': ?existingDeferrals,
      'secondaryPhone': ?existingSecondaryPhone,
      'guarantorName': ?existingGuarantorName,
      'guarantorPhone': ?existingGuarantorPhone,
      'productDescription': ?existingProductDescription,
      'firstDueDate': ?existingFirstDueDate,
      'statusOverride': ?existingStatusOverride,
    };
    final payload = <String, dynamic>{
      'v': _promissoryNotesSchemaVersion,
      ...notes,
    };
    final now = DateTime.now();
    await _db.into(_db.appMeta).insertOnConflictUpdate(
      AppMetaCompanion.insert(
        key: _promissoryNotesStorageKey,
        value: jsonEncode(payload),
        updatedAt: now,
      ),
    );
  }

  Future<void> _writeStatusOverrideInMeta(
    String contractId,
    String? statusOverride,
    DateTime now,
  ) async {
    final notes = await _loadPromissoryNotes();
    final existing = Map<String, dynamic>.from(notes[contractId] ?? const {});
    if (statusOverride == null) {
      existing.remove('statusOverride');
    } else {
      existing['statusOverride'] = statusOverride;
    }
    if (existing.isEmpty) {
      notes.remove(contractId);
    } else {
      notes[contractId] = existing;
    }
    final payload = <String, dynamic>{
      'v': _promissoryNotesSchemaVersion,
      ...notes,
    };
    await _db.into(_db.appMeta).insertOnConflictUpdate(
      AppMetaCompanion.insert(
        key: _promissoryNotesStorageKey,
        value: jsonEncode(payload),
        updatedAt: now,
      ),
    );
  }

  @override
  Future<Either<Failure, CustomerInstallmentEntity>> getContract(String id) async {
    final row = await (_db.select(_db.customerInstallments)
      ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (row == null) {
      return const Left(ServerFailure('العقد غير موجود'));
    }
    final notes = await _loadPromissoryNotes();
    return Right(_mapContract(row, notes));
  }

  @override
  Future<Either<Failure, List<CustomerInstallmentEntity>>> listContracts({
    String? customerId,
    String? status,
    DateTime? fromDate,
    DateTime? toDate,
  }) async {
    var query = _db.select(_db.customerInstallments)..where((t) => t.deletedAt.isNull());
    if (customerId != null) {
      query = query..where((t) => t.customerId.equals(customerId));
    }
    if (status != null &&
        status != 'legal_case' &&
        status != 'written_off' &&
        status != 'active') {
      query = query..where((t) => t.status.equals(status));
    }
    if (fromDate != null) {
      query = query..where((t) => t.startDate.isBiggerOrEqualValue(fromDate));
    }
    if (toDate != null) {
      query = query..where((t) => t.startDate.isSmallerOrEqualValue(toDate));
    }
    final rows = await (query..orderBy([(t) => OrderingTerm.desc(t.createdAt)])).get();
    final notes = await _loadPromissoryNotes();
    final mapped = rows.map((r) => _mapContract(r, notes));
    final result = status == null
        ? mapped.toList()
        : mapped.where((c) => c.status == status).toList();
    return Right(result);
  }

  @override
  Future<Either<Failure, List<CustomerInstallmentEntity>>> listOverdueContracts() async {
    final rows = await (_db.select(_db.customerInstallments)
      ..where((t) => t.deletedAt.isNull() & t.status.isNotIn(['completed', 'cancelled', 'legal_case']) & t.remainingPiasters.isBiggerThanValue(0)))
      .get();
    final now = DateTime.now();
    final notes = await _loadPromissoryNotes();
    final overdue = rows
      .map((r) => _mapContract(r, notes))
      .where((c) => c.statusAt(now) == 'overdue')
      .toList();
    return Right(overdue);
  }

  @override
  Future<Either<Failure, List<CustomerInstallmentsSummary>>> getGroupedByCustomer({
    required DateTime now,
    bool includeInactive = false,
  }) async {
    try {
      final allRows = await (_db.select(_db.customerInstallments)
            ..where((c) => c.deletedAt.isNull()))
          .get();

      final notes = await _loadPromissoryNotes();
      final allEntities = allRows.map((r) => _mapContract(r, notes)).toList();
      if (allEntities.isEmpty) return const Right([]);

      final targetEntities = allEntities.where((c) {
        if (includeInactive) return true;
        final status = c.statusAt(now);
        return status == 'active' || status == 'overdue' || status == 'legal_case';
      }).toList();
      if (targetEntities.isEmpty) return const Right([]);

      final byCustomer = <String, List<CustomerInstallmentEntity>>{};
      for (final c in targetEntities) {
        byCustomer.putIfAbsent(c.customerId, () => []).add(c);
      }

      final customerIds = byCustomer.keys.toList();
      final customerRows = await (_db.select(_db.customers)
            ..where((c) => c.id.isIn(customerIds)))
          .get();
      final nameMap = {for (final c in customerRows) c.id: c.name};
      final phoneMap = {for (final c in customerRows) c.id: c.phone};

      final summaries = byCustomer.entries.map((entry) {
        final contracts = entry.value;
        final totalRemaining = contracts.fold<int>(0, (s, c) => s + c.remainingPiasters);
        final totalMonthly = contracts
            .where((c) {
              final st = c.statusAt(now);
              return st != 'completed' && st != 'cancelled' && st != 'written_off';
            })
            .fold<int>(0, (s, c) => s + c.monthlyAmountPiasters);
        final fallbackName = entry.key.length > 8
            ? 'عميل ${entry.key.substring(0, 8)}'
            : 'عميل ${entry.key}';

        return CustomerInstallmentsSummary(
          customerId: entry.key,
          customerName: nameMap[entry.key] ?? fallbackName,
          customerPhone: phoneMap[entry.key] ?? '',
          contractsCount: contracts.length,
          totalRemainingPiasters: totalRemaining,
          totalMonthlyAmountPiasters: totalMonthly,
          currentMonthDuePiasters: totalMonthly,
          contracts: contracts,
        );
      }).toList();

      return Right(summaries);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Unit>> cancelContract({
    required String contractId,
    required String pin,
    String? reason,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    if (!await _featureGate.isCurrentUserAdmin()) {
      return const Left(AuthFailure('غير مصرح: إلغاء عقد التقسيط متاح للمدير فقط'));
    }

    final pinResult = await _pinService.verifyPin(pin: pin, operation: 'cancel_contract');
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    final contract = await (_db.select(_db.customerInstallments)
      ..where((t) => t.id.equals(contractId) & t.deletedAt.isNull()))
      .getSingleOrNull();
    if (contract == null) {
      return const Left(ServerFailure('العقد غير موجود'));
    }
    if (contract.status == 'completed') {
      return const Left(ServerFailure('لا يمكن إلغاء عقد مكتمل'));
    }
    if (contract.status == 'cancelled') {
      return const Left(ServerFailure('العقد ملغى بالفعل'));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';
    final now = DateTime.now();
    final trimmedReason = reason?.trim();

    await _txWriter.write(
      writeFn: () async {
        await (_db.update(_db.customerInstallments)..where((t) => t.id.equals(contractId))).write(
          CustomerInstallmentsCompanion(
            status: const Value('cancelled'),
            updatedAt: Value(now),
          ),
        );

        if (trimmedReason != null && trimmedReason.isNotEmpty) {
          final notes = await _loadPromissoryNotes();
          final existing = Map<String, dynamic>.from(
            notes[contractId] ?? <String, dynamic>{},
          );
          final dateStr =
              '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
          final cancelLine = 'إلغاء العقد ($dateStr): $trimmedReason';
          final prevNotes = (existing['contractNotes'] as String?)?.trim();
          existing['contractNotes'] =
              (prevNotes != null && prevNotes.isNotEmpty)
                  ? '$prevNotes\n$cancelLine'
                  : cancelLine;
          notes[contractId] = existing;
          await _db.into(_db.appMeta).insertOnConflictUpdate(
                AppMetaCompanion.insert(
                  key: _promissoryNotesStorageKey,
                  value: jsonEncode(notes),
                  updatedAt: now,
                ),
              );
        }
      },
      branchId: branchId,
      entity: 'customer_installments',
      entityId: contractId,
      operation: 'cancel',
      userId: userId,
      oldValue: contract.status,
      newValue: 'cancelled',
      auditAction: 'installment_contract_cancelled',
      payload: jsonEncode({
        'contractId': contractId,
        if (trimmedReason != null && trimmedReason.isNotEmpty)
          'reason': trimmedReason,
      }),
    );

    return const Right(unit);
  }

  @override
  Future<Either<Failure, Unit>> updateLegalStatus({
    required String contractId,
    required bool isLegalCase,
  }) async {
    try {
      if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
        return Left(FeatureDisabledFailure(FeatureKeys.installments));
      }
      final contract = await (_db.select(_db.customerInstallments)
        ..where((t) => t.id.equals(contractId) & t.deletedAt.isNull()))
        .getSingleOrNull();
      if (contract == null) {
        return const Left(ServerFailure('العقد غير موجود'));
      }
      if (contract.status == 'completed' || contract.status == 'cancelled' || contract.status == 'written_off') {
        return const Left(ServerFailure('لا يمكن تغيير حالة عقد مكتمل أو ملغي أو معدوم'));
      }

      final newStatus = isLegalCase ? 'legal_case' : 'active';
      final now = DateTime.now();
      final branchId = await _branchProvider.getBranchId();
      final user = await _auth.getCachedUser();
      final userId = user?.id ?? 'admin';

      await _txWriter.write(
        writeFn: () async {
          await (_db.update(_db.customerInstallments)..where((t) => t.id.equals(contractId))).write(
            CustomerInstallmentsCompanion(
              // Keep DB column within SQLite CHECK(status IN ('active','completed','overdue','cancelled'))
              status: const Value('active'),
              updatedAt: Value(now),
            ),
          );
          await _writeStatusOverrideInMeta(
            contractId,
            isLegalCase ? 'legal_case' : null,
            now,
          );
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: isLegalCase ? 'mark_legal_case' : 'unmark_legal_case',
        userId: userId,
        oldValue: contract.status,
        newValue: newStatus,
        auditAction: isLegalCase ? 'installment_legal_case_opened' : 'installment_legal_case_closed',
        payload: jsonEncode({'contractId': contractId, 'isLegalCase': isLegalCase}),
      );

      return const Right(unit);
    } catch (e) {
      return Left(ServerFailure('فشل تحديث حالة العقد القانونية: $e'));
    }
  }

  @override
  Future<Either<Failure, Unit>> writeOffBadDebt({
    required String contractId,
    required String reason,
    required String pin,
  }) async {
    try {
      if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
        return Left(FeatureDisabledFailure(FeatureKeys.installments));
      }
      if (!await _featureGate.isCurrentUserAdmin()) {
        return const Left(AuthFailure('غير مصرح: إعدام الديون متاح للمدير فقط'));
      }

      final pinResult = await _pinService.verifyPin(pin: pin, operation: 'write_off_bad_debt');
      if (!pinResult.ok) {
        return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
      }

      final contract = await (_db.select(_db.customerInstallments)
        ..where((t) => t.id.equals(contractId) & t.deletedAt.isNull()))
        .getSingleOrNull();
      if (contract == null) {
        return const Left(ServerFailure('العقد غير موجود'));
      }
      if (contract.status == 'completed' || contract.status == 'cancelled' || contract.status == 'written_off') {
        return const Left(ServerFailure('لا يمكن إعدام دين لعقد مكتمل أو ملغي أو معدوم بالفعل'));
      }

      final now = DateTime.now();
      final branchId = await _branchProvider.getBranchId();
      final user = await _auth.getCachedUser();
      final userId = user?.id ?? 'admin';

      await _txWriter.write(
        writeFn: () async {
          // 1. Mark contract as written off (use 'cancelled' to satisfy SQLite CHECK constraint;
          // statusOverride preserves 'written_off' cleanly without altering schema).
          await (_db.update(_db.customerInstallments)..where((t) => t.id.equals(contractId))).write(
            CustomerInstallmentsCompanion(
              status: const Value('cancelled'),
              updatedAt: Value(now),
            ),
          );
          await _writeStatusOverrideInMeta(contractId, 'written_off', now);

          // 2. Blacklist customer
          await (_db.update(_db.customers)..where((t) => t.id.equals(contract.customerId))).write(
            CustomersCompanion(
              customerType: const Value('blacklisted'),
              updatedAt: Value(now),
            ),
          );
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'write_off_bad_debt',
        userId: userId,
        oldValue: contract.status,
        newValue: 'written_off',
        auditAction: 'installment_bad_debt_write_off',
        payload: jsonEncode({
          'contractId': contractId,
          'customerId': contract.customerId,
          'remainingPiasters': contract.remainingPiasters,
          'reason': reason,
        }),
      );

      return const Right(unit);
    } catch (e) {
      return Left(ServerFailure('فشل إعدام الدين: $e'));
    }
  }

  @override
  Future<Either<Failure, Unit>> markPromissoryNoteDelivered({
    required String contractId,
    required bool delivered,
    DateTime? deliveredAt,
    bool hasNote = true,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    await _savePromissoryNote(contractId, delivered, deliveredAt, hasNote: hasNote);
    return const Right(unit);
  }

  @override
  Future<Either<Failure, CustomerInstallmentEntity>> rescheduleContract({
    required String contractId,
    required int newInstallmentsCount,
    required int newIntervalDays,
    required DateTime newFirstDueDate,
    int extensionFeePiasters = 0,
    String? notes,
    required String pin,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    final pinRes = await _pinService.verifyPin(
      pin: pin,
      operation: 'reschedule_contract',
    );
    if (!pinRes.ok) {
      return Left(AuthFailure(pinRes.error ?? 'فشل التحقق من الرقم السري'));
    }

    if (newInstallmentsCount < 1) {
      return const Left(ServerFailure('عدد الأقساط الجديدة يجب أن يكون 1 على الأقل'));
    }
    if (extensionFeePiasters < 0) {
      return const Left(ServerFailure('رسوم التمديد لا يمكن أن تكون سالبة'));
    }
    if (newIntervalDays < 0) {
      return const Left(ServerFailure('دورية السداد غير صالحة'));
    }

    final contractRes = await getContract(contractId);
    if (contractRes.isLeft()) {
      return Left(contractRes.fold((f) => f, (_) => const ServerFailure('العقد غير موجود')));
    }
    final contract = contractRes.getOrElse(() => throw Exception());

    if (contract.status == 'completed' ||
        contract.status == 'cancelled' ||
        contract.status == 'written_off' ||
        contract.status == 'cancelled_bad_debt' ||
        contract.remainingPiasters <= 0) {
      return const Left(
        ServerFailure('لا يمكن إعادة جدولة عقد مكتمل أو ملغى أو بدون رصيد متبقي'),
      );
    }

    final paymentsRes = await listPayments(contractId);
    final payments = paymentsRes.getOrElse(() => []);
    final currentBuilt = InstallmentCalculator.buildScheduleWithReschedule(
      contract: contract,
      payments: payments,
    );

    final preservedPaidEntries = <PreservedInstallmentEntry>[];
    for (final alloc in currentBuilt.allocations) {
      if (alloc.totalPaidPiasters > 0) {
        preservedPaidEntries.add(
          PreservedInstallmentEntry(
            installmentNumber: preservedPaidEntries.length + 1,
            dueDate: alloc.entry.dueDate,
            amountPiasters: alloc.totalPaidPiasters,
            paidPiasters: alloc.totalPaidPiasters,
            paidAt: alloc.paidAt,
          ),
        );
      }
    }

    final totalDuration = preservedPaidEntries.length + newInstallmentsCount;
    if (totalDuration > 120) {
      return Left(
        ServerFailure(
          'إجمالي أقساط العقد ($totalDuration) يتجاوز الحد الأقصى المسموح به (120 قسطاً)',
        ),
      );
    }

    final newScheduleRes = InstallmentCalculator.calculateRescheduledSchedule(
      remainingPiasters: contract.remainingPiasters,
      extensionFeePiasters: extensionFeePiasters,
      installmentsCount: newInstallmentsCount,
      firstDueDate: newFirstDueDate,
      intervalDays: newIntervalDays,
      startInstallmentNumber: preservedPaidEntries.length + 1,
    );
    if (newScheduleRes.isLeft()) {
      return Left(newScheduleRes.fold((f) => f, (_) => const ServerFailure('خطأ في الحساب')));
    }
    final newSchedule = newScheduleRes.getOrElse(() => []);
    final newRemaining = contract.remainingPiasters + extensionFeePiasters;
    final newMonthlyAmount = newSchedule.first.amountPiasters;
    final newEndDate = newSchedule.last.dueDate;

    final now = DateTime.now();
    final newStatus =
        (contract.status == 'overdue' && !now.isAfter(newEndDate))
            ? 'active'
            : (contract.status == 'legal_case' ? 'legal_case' : 'active');
    final dbStatus = newStatus == 'legal_case' ? 'active' : newStatus;

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';

    final rescheduleInfo = ContractRescheduleInfo(
      rescheduledAt: now,
      previousRemainingPiasters: contract.remainingPiasters,
      extensionFeePiasters: extensionFeePiasters,
      rescheduledRemainingPiasters: newRemaining,
      newInstallmentsCount: newInstallmentsCount,
      newIntervalDays: newIntervalDays,
      newFirstDueDate: DateTime(
        newFirstDueDate.year,
        newFirstDueDate.month,
        newFirstDueDate.day,
      ),
      preservedPaidEntries: preservedPaidEntries,
    );

    final dateStr =
        '${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')}';
    final remStr = (contract.remainingPiasters / 100.0).toStringAsFixed(2);
    final feePart = extensionFeePiasters > 0
        ? ' + رسوم تمديد ${(extensionFeePiasters / 100.0).toStringAsFixed(2)} ج.م'
        : '';
    final customNotePart =
        notes != null && notes.trim().isNotEmpty ? ' — ${notes.trim()}' : '';
    final newNoteLine =
        'تمديد / إعادة جدولة ($dateStr): المتبقي $remStr ج.م على $newInstallmentsCount قسط (${InstallmentCalculator.formatIntervalLabel(newIntervalDays)})$feePart$customNotePart';

    final updatedContractNotes =
        contract.contractNotes != null && contract.contractNotes!.trim().isNotEmpty
            ? '${contract.contractNotes!.trim()}\n$newNoteLine'
            : newNoteLine;

    try {
      await _txWriter.write(
        writeFn: () async {
          await (_db.update(_db.customerInstallments)
                ..where((t) => t.id.equals(contractId)))
              .write(
            CustomerInstallmentsCompanion(
              remainingPiasters: Value(newRemaining),
              durationMonths: Value(totalDuration),
              monthlyAmountPiasters: Value(newMonthlyAmount),
              endDate: Value(newEndDate),
              status: Value(dbStatus),
              updatedAt: Value(now),
            ),
          );

          final metaMap = await _loadPromissoryNotes();
          final existing = Map<String, dynamic>.from(metaMap[contractId] ?? {});
          existing['delivered'] ??= contract.promissoryNoteDelivered;
          existing['hasNote'] ??= contract.hasPromissoryNote;
          existing['intervalDays'] = newIntervalDays;
          existing['reschedule'] = rescheduleInfo.toMap();
          existing['contractNotes'] = updatedContractNotes;
          metaMap[contractId] = existing;

          await _db.into(_db.appMeta).insertOnConflictUpdate(
            AppMetaCompanion.insert(
              key: _promissoryNotesStorageKey,
              value: jsonEncode(metaMap),
              updatedAt: now,
            ),
          );
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'reschedule',
        userId: userId,
        oldValue: jsonEncode({
          'remainingPiasters': contract.remainingPiasters,
          'durationMonths': contract.durationMonths,
          'endDate': contract.endDate.toIso8601String(),
        }),
        newValue: jsonEncode({
          'remainingPiasters': newRemaining,
          'durationMonths': totalDuration,
          'endDate': newEndDate.toIso8601String(),
        }),
        auditAction: 'installment_contract_rescheduled',
        payload: jsonEncode({
          'contractId': contractId,
          'previousRemainingPiasters': contract.remainingPiasters,
          'extensionFeePiasters': extensionFeePiasters,
          'newRemainingPiasters': newRemaining,
          'newInstallmentsCount': newInstallmentsCount,
          'newIntervalDays': newIntervalDays,
          'newFirstDueDate': newFirstDueDate.toIso8601String(),
        }),
      );
    } catch (e) {
      return Left(ServerFailure('فشل إعادة جدولة العقد: $e'));
    }

    return Right(
      contract.copyWith(
        remainingPiasters: newRemaining,
        durationMonths: totalDuration,
        monthlyAmountPiasters: newMonthlyAmount,
        endDate: newEndDate,
        status: dbStatus,
        updatedAt: now,
        intervalDays: newIntervalDays,
        rescheduleInfo: rescheduleInfo,
        contractNotes: updatedContractNotes,
      ),
    );
  }

  @override
  Future<int> applyAutomationPolicyToExistingContracts(
    InstallmentAutomationSettings settings,
  ) async {
    if (settings.underpaymentBehavior ==
        InstallmentUnderpaymentBehavior.keepOpen) {
      return 0;
    }
    var mergedCount = 0;
    final now = DateTime.now();

    await _db.transaction(() async {
      final contractRows = await (_db.select(_db.customerInstallments)
            ..where(
              (c) =>
                  c.deletedAt.isNull() &
                  c.remainingPiasters.isBiggerThanValue(0) &
                  c.status.isNotIn(
                    const ['completed', 'cancelled', 'written_off'],
                  ),
            ))
          .get();
      if (contractRows.isEmpty) return;

      final contractIds = contractRows.map((r) => r.id).toList();
      final allPaymentRows = await (_db.select(_db.installmentPayments)
            ..where(
              (p) =>
                  p.customerInstallmentId.isIn(contractIds) &
                  p.deletedAt.isNull(),
            )
            ..orderBy([(p) => OrderingTerm.asc(p.paidAt)]))
          .get();
      final paymentsByContract = <String, List<InstallmentPaymentEntity>>{};
      for (final p in allPaymentRows) {
        paymentsByContract
            .putIfAbsent(p.customerInstallmentId, () => [])
            .add(_mapPayment(p));
      }

      final notesMap = await _loadPromissoryNotes();
      var anyMetaChanged = false;
      final mode =
          settings.underpaymentDestination ==
                  InstallmentUnderpaymentDestination.next
              ? InstallmentDeferralMode.mergeRemainderIntoNext
              : InstallmentDeferralMode.mergeRemainderIntoLast;

      for (final row in contractRows) {
        var workingContract = _mapContract(row, notesMap);
        final payEntities =
            paymentsByContract[row.id] ?? const <InstallmentPaymentEntity>[];
        if (payEntities.isEmpty) continue;

        final workingDeferrals =
            List<InstallmentDeferralRecord>.from(workingContract.deferrals);
        final processedNumbers = <int>{};
        final maxSteps = workingContract.durationMonths + 5;
        var contractChanged = false;
        DateTime latestEndDate = workingContract.endDate;

        for (var step = 0; step < maxSteps; step++) {
          final built = InstallmentCalculator.buildScheduleWithReschedule(
            contract: workingContract,
            payments: payEntities,
          );
          if (built.schedule.isEmpty) break;

          final pending = built.allocations
              .where((a) => !a.isPaid && a.remainingPiasters > 0)
              .toList();
          if (pending.isEmpty) break;

          InstallmentScheduleAllocation? targetAlloc;
          var targetPendingIdx = -1;
          for (var i = 0; i < pending.length; i++) {
            final a = pending[i];
            if (processedNumbers.contains(a.entry.installmentNumber)) continue;
            if (a.totalPaidPiasters <= 0) continue;
            final eligible =
                settings.underpaymentBehavior ==
                        InstallmentUnderpaymentBehavior.alwaysMergeToLast ||
                    (settings.underpaymentBehavior ==
                            InstallmentUnderpaymentBehavior.mergeSmallRemainder &&
                        a.remainingPiasters <=
                            settings.smallRemainderThresholdPiasters);
            if (eligible) {
              targetAlloc = a;
              targetPendingIdx = i;
              break;
            }
          }
          if (targetAlloc == null) break;

          final targetNum = targetAlloc.entry.installmentNumber;
          processedNumbers.add(targetNum);

          final destDue =
              (mode == InstallmentDeferralMode.mergeRemainderIntoNext &&
                      targetPendingIdx + 1 < pending.length)
                  ? pending[targetPendingIdx + 1].entry.dueDate
                  : (mode == InstallmentDeferralMode.mergeRemainderIntoNext
                      ? InstallmentCalculator.addInstallmentInterval(
                          targetAlloc.entry.dueDate,
                          1,
                          intervalDays: workingContract.intervalDays,
                        )
                      : built.schedule.last.dueDate);

          final record = InstallmentDeferralRecord(
            installmentNumber: targetNum,
            mode: mode,
            reason: 'ترحيل متبقي تلقائي على العقود الحالية',
            deferredAt: now,
            originalDueDate: targetAlloc.entry.dueDate,
            newDueDate: destDue,
            paidBeforeDeferralPiasters: targetAlloc.totalPaidPiasters,
          );

          workingDeferrals.removeWhere(
            (d) =>
                d.installmentNumber == targetNum &&
                (d.mode == InstallmentDeferralMode.mergeRemainderIntoLast ||
                    d.mode == InstallmentDeferralMode.mergeRemainderIntoNext),
          );
          workingDeferrals.add(record);
          workingContract = workingContract.copyWith(deferrals: workingDeferrals);
          contractChanged = true;
          mergedCount++;
        }

        if (contractChanged) {
          final rebuilt = InstallmentCalculator.buildScheduleWithReschedule(
            contract: workingContract,
            payments: payEntities,
          );
          if (rebuilt.schedule.isNotEmpty &&
              rebuilt.schedule.last.dueDate.isAfter(latestEndDate)) {
            latestEndDate = rebuilt.schedule.last.dueDate;
            await (_db.update(_db.customerInstallments)
                  ..where((t) => t.id.equals(row.id)))
                .write(
              CustomerInstallmentsCompanion(
                endDate: Value(latestEndDate),
                updatedAt: Value(now),
              ),
            );
          }

          final existingMeta = Map<String, dynamic>.from(notesMap[row.id] ?? {});
          existingMeta['delivered'] ??= workingContract.promissoryNoteDelivered;
          existingMeta['hasNote'] ??= workingContract.hasPromissoryNote;
          existingMeta['deferrals'] =
              workingDeferrals.map((d) => d.toMap()).toList();
          notesMap[row.id] = existingMeta;
          anyMetaChanged = true;
        }
      }

      if (anyMetaChanged) {
        await _db.into(_db.appMeta).insertOnConflictUpdate(
              AppMetaCompanion.insert(
                key: _promissoryNotesStorageKey,
                value: jsonEncode(notesMap),
                updatedAt: now,
              ),
            );
      }
    });

    return mergedCount;
  }

  @override
  Future<Either<Failure, CustomerInstallmentEntity>> deferInstallment({
    required String contractId,
    required int installmentNumber,
    required InstallmentDeferralMode mode,
    required String reason,
    required String pin,
    DateTime? customDueDate,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    final pinRes = await _pinService.verifyPin(
      pin: pin,
      operation: 'defer_installment',
    );
    if (!pinRes.ok) {
      return Left(AuthFailure(pinRes.error ?? 'فشل التحقق من الرقم السري'));
    }

    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) {
      return const Left(ServerFailure('يرجى إدخال سبب ترحيل القسط'));
    }
    if (mode == InstallmentDeferralMode.customDate && customDueDate == null) {
      return const Left(ServerFailure('يرجى تحديد التاريخ الجديد للقسط'));
    }

    final contractRes = await getContract(contractId);
    if (contractRes.isLeft()) {
      return Left(
        contractRes.fold((f) => f, (_) => const ServerFailure('العقد غير موجود')),
      );
    }
    final contract = contractRes.getOrElse(() => throw Exception());

    if (contract.status == 'completed' ||
        contract.status == 'cancelled' ||
        contract.status == 'written_off' ||
        contract.status == 'cancelled_bad_debt' ||
        contract.remainingPiasters <= 0) {
      return const Left(
        ServerFailure('لا يمكن ترحيل قسط في عقد مكتمل أو ملغى'),
      );
    }

    final paymentsRes = await listPayments(contractId);
    final payments = paymentsRes.getOrElse(() => []);
    final currentBuilt = InstallmentCalculator.buildScheduleWithReschedule(
      contract: contract,
      payments: payments,
    );

    final targetAlloc = currentBuilt.allocations
        .where((a) => a.entry.installmentNumber == installmentNumber)
        .firstOrNull;
    if (targetAlloc == null) {
      return const Left(ServerFailure('القسط المطلوب ترحيله غير موجود'));
    }
    if (targetAlloc.isPaid) {
      return const Left(ServerFailure('لا يمكن ترحيل قسط مدفوع بالفعل'));
    }

    final effectiveInterval =
        contract.rescheduleInfo?.newIntervalDays ?? contract.intervalDays;
    final now = DateTime.now();

    if (mode == InstallmentDeferralMode.carryRemainderToEnd &&
        currentBuilt.schedule.length + 1 > 120) {
      return const Left(
        ServerFailure('لا يمكن إضافة قسط جديد لأن إجمالي الأقساط سيتجاوز 120 قسطاً'),
      );
    }

    final DateTime computedNewDue;
    if (mode == InstallmentDeferralMode.customDate) {
      computedNewDue = customDueDate!;
    } else if (mode == InstallmentDeferralMode.shiftRemaining) {
      computedNewDue = InstallmentCalculator.addInstallmentInterval(
        targetAlloc.entry.dueDate,
        1,
        intervalDays: effectiveInterval,
      );
    } else if (mode == InstallmentDeferralMode.mergeRemainderIntoNext &&
        currentBuilt.schedule.length > targetAlloc.entry.installmentNumber) {
      computedNewDue =
          currentBuilt.schedule[targetAlloc.entry.installmentNumber].dueDate;
    } else if (mode == InstallmentDeferralMode.mergeRemainderIntoLast &&
        currentBuilt.schedule.length > targetAlloc.entry.installmentNumber) {
      computedNewDue = currentBuilt.schedule.last.dueDate;
    } else {
      var maxDue = currentBuilt.schedule.first.dueDate;
      for (final e in currentBuilt.schedule) {
        if (e.dueDate.isAfter(maxDue)) maxDue = e.dueDate;
      }
      computedNewDue = InstallmentCalculator.addInstallmentInterval(
        maxDue,
        1,
        intervalDays: effectiveInterval,
      );
    }

    final record = InstallmentDeferralRecord(
      installmentNumber: installmentNumber,
      mode: mode,
      reason: cleanReason,
      deferredAt: now,
      originalDueDate: targetAlloc.entry.dueDate,
      newDueDate: computedNewDue,
      paidBeforeDeferralPiasters:
          (mode == InstallmentDeferralMode.carryRemainderToEnd ||
                  mode == InstallmentDeferralMode.mergeRemainderIntoLast ||
                  mode == InstallmentDeferralMode.mergeRemainderIntoNext)
              ? targetAlloc.totalPaidPiasters
              : null,
    );

    final updatedDeferrals = [...contract.deferrals, record];
    final updatedContractTemp = contract.copyWith(deferrals: updatedDeferrals);
    final updatedBuilt = InstallmentCalculator.buildScheduleWithReschedule(
      contract: updatedContractTemp,
      payments: payments,
    );

    var newEndDate = contract.endDate;
    if (updatedBuilt.schedule.isNotEmpty) {
      newEndDate = updatedBuilt.schedule.first.dueDate;
      for (final e in updatedBuilt.schedule) {
        if (e.dueDate.isAfter(newEndDate)) newEndDate = e.dueDate;
      }
    }

    // If contract was overdue and deferral pushed due dates past today, return to active
    final todayDate = DateTime(now.year, now.month, now.day);
    final hasAnyOverdue = updatedBuilt.allocations.any((a) {
      if (a.isPaid) return false;
      final d = DateTime(a.entry.dueDate.year, a.entry.dueDate.month, a.entry.dueDate.day);
      return todayDate.isAfter(d);
    });
    final newStatus =
        (!hasAnyOverdue && !now.isAfter(newEndDate) && contract.status == 'overdue')
            ? 'active'
            : (contract.status == 'overdue' && !now.isAfter(newEndDate) ? 'active' : contract.status);
    final dbStatus = newStatus == 'legal_case' ? 'active' : newStatus;

    final dateStr =
        '${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')}';
    final newDueStr =
        '${computedNewDue.year}/${computedNewDue.month.toString().padLeft(2, '0')}/${computedNewDue.day.toString().padLeft(2, '0')}';
    final modeLabel = switch (mode) {
      InstallmentDeferralMode.shiftRemaining => 'ترحيل دورية للأمام',
      InstallmentDeferralMode.carryRemainderToEnd =>
        'إقفال على المدفوع وترحيل المتبقي لنهاية العقد',
      InstallmentDeferralMode.mergeRemainderIntoLast =>
        'إقفال على المدفوع وإضافة المتبقي على آخر قسط',
      InstallmentDeferralMode.mergeRemainderIntoNext =>
        'إقفال على المدفوع وإضافة المتبقي على القسط التالي',
      InstallmentDeferralMode.moveToEnd => 'نقل لنهاية العقد',
      InstallmentDeferralMode.customDate => 'تأجيل لتاريخ محدد',
    };
    final noteLine =
        'ترحيل قسط #$installmentNumber ($dateStr): $modeLabel إلى $newDueStr — السبب: $cleanReason';
    final updatedContractNotes =
        contract.contractNotes != null && contract.contractNotes!.trim().isNotEmpty
            ? '${contract.contractNotes!.trim()}\n$noteLine'
            : noteLine;

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'admin';

    try {
      await _txWriter.write(
        writeFn: () async {
          await (_db.update(_db.customerInstallments)
                ..where((t) => t.id.equals(contractId)))
              .write(
            CustomerInstallmentsCompanion(
              endDate: Value(newEndDate),
              status: Value(dbStatus),
              updatedAt: Value(now),
            ),
          );

          final metaMap = await _loadPromissoryNotes();
          final existing = Map<String, dynamic>.from(metaMap[contractId] ?? {});
          existing['delivered'] ??= contract.promissoryNoteDelivered;
          existing['hasNote'] ??= contract.hasPromissoryNote;
          existing['deferrals'] = updatedDeferrals.map((d) => d.toMap()).toList();
          existing['contractNotes'] = updatedContractNotes;
          metaMap[contractId] = existing;

          await _db.into(_db.appMeta).insertOnConflictUpdate(
            AppMetaCompanion.insert(
              key: _promissoryNotesStorageKey,
              value: jsonEncode(metaMap),
              updatedAt: now,
            ),
          );
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'defer_installment',
        userId: userId,
        oldValue: jsonEncode({'endDate': contract.endDate.toIso8601String()}),
        newValue: jsonEncode({'endDate': newEndDate.toIso8601String()}),
        auditAction: 'installment_deferred',
        payload: jsonEncode(record.toMap()),
      );
    } catch (e) {
      return Left(ServerFailure('فشل ترحيل القسط: $e'));
    }

    return Right(
      contract.copyWith(
        endDate: newEndDate,
        status: dbStatus,
        updatedAt: now,
        deferrals: updatedDeferrals,
        contractNotes: updatedContractNotes,
      ),
    );
  }

  @override
  Future<Either<Failure, Unit>> updateContractContactInfo({
    required String contractId,
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
    String? productDescription,
    String? contractNotes,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    final metaMap = await _loadPromissoryNotes();
    final existing = Map<String, dynamic>.from(metaMap[contractId] ?? {});
    existing['delivered'] ??= false;
    existing['hasNote'] ??= true;
    void setOrRemove(String key, String? value) {
      if (value != null && value.trim().isNotEmpty) {
        existing[key] = value.trim();
      } else {
        existing.remove(key);
      }
    }
    setOrRemove('secondaryPhone', secondaryPhone);
    setOrRemove('guarantorName', guarantorName);
    setOrRemove('guarantorPhone', guarantorPhone);
    if (productDescription != null) {
      setOrRemove('productDescription', productDescription);
    }
    if (contractNotes != null) {
      setOrRemove('contractNotes', contractNotes);
    }
    metaMap[contractId] = existing;

    await _db.into(_db.appMeta).insertOnConflictUpdate(
      AppMetaCompanion.insert(
        key: _promissoryNotesStorageKey,
        value: jsonEncode(metaMap),
        updatedAt: DateTime.now(),
      ),
    );
    return const Right(unit);
  }

  @override
  Future<List<({String name, String phone})>> getSavedGuarantors({
    String? customerId,
  }) async {
    final metaMap = await _loadPromissoryNotes();
    if (metaMap.isEmpty) return const [];

    Set<String> customerContractIds = const {};
    if (customerId != null && customerId.isNotEmpty) {
      final rows = await (_db.select(_db.customerInstallments)
            ..where(
              (c) => c.customerId.equals(customerId) & c.deletedAt.isNull(),
            ))
          .get();
      customerContractIds = rows.map((r) => r.id).toSet();
    }

    final prioritized = <({String name, String phone})>[];
    final others = <({String name, String phone})>[];
    final seen = <String>{};

    void addEntry(String contractId, Map<String, dynamic> info) {
      final name = (info['guarantorName'] as String?)?.trim() ?? '';
      if (name.isEmpty) return;
      final phone = (info['guarantorPhone'] as String?)?.trim() ?? '';
      final key = '${name.toLowerCase()}|$phone';
      if (!seen.add(key)) return;
      final item = (name: name, phone: phone);
      if (customerContractIds.contains(contractId)) {
        prioritized.add(item);
      } else {
        others.add(item);
      }
    }

    // Add customer's own contracts first so they always take priority in seen set
    for (final id in customerContractIds) {
      final info = metaMap[id];
      if (info != null) addEntry(id, info);
    }
    for (final entry in metaMap.entries) {
      addEntry(entry.key, entry.value);
    }

    return [...prioritized, ...others];
  }

  @override
  Future<Either<Failure, CustomerInstallmentEntity>> applyWaiverDiscount({
    required String contractId,
    required int waiverPiasters,
    required String reason,
    required String pin,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }
    if (waiverPiasters <= 0) {
      return const Left(ServerFailure('مبلغ الخصم يجب أن يكون أكبر من صفر'));
    }
    final cleanReason = reason.trim().isEmpty
        ? 'خصم سماح / جبر مبلغ'
        : reason.trim();

    final pinResult = await _pinService.verifyPin(
      pin: pin,
      operation: 'waiver_discount',
    );
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'unknown';
    final now = DateTime.now();
    final paymentId = const Uuid().v4();

    var txOldRemaining = 0;
    var txNewRemaining = 0;

    try {
      await _txWriter.write(
        writeFn: () async {
          final row = await (_db.select(_db.customerInstallments)
                ..where(
                  (t) => t.id.equals(contractId) & t.deletedAt.isNull(),
                ))
              .getSingleOrNull();
          if (row == null) {
            throw const _WaiverConflictException('العقد غير موجود');
          }
          if (row.status == 'completed' ||
              row.status == 'cancelled' ||
              row.status == 'written_off') {
            throw const _WaiverConflictException(
              'لا يمكن تطبيق خصم سماح على عقد منتهي أو ملغي',
            );
          }
          if (waiverPiasters > row.remainingPiasters) {
            throw const _WaiverConflictException(
              'مبلغ الخصم أكبر من المتبقي الحالي في العقد',
            );
          }

          txOldRemaining = row.remainingPiasters;
          txNewRemaining =
              (txOldRemaining - waiverPiasters).clamp(0, txOldRemaining);
          final newStatus = txNewRemaining == 0 ? 'completed' : row.status;

          final updatedRows = await (_db.update(_db.customerInstallments)
                ..where(
                  (t) =>
                      t.id.equals(contractId) &
                      t.deletedAt.isNull() &
                      t.remainingPiasters
                          .isBiggerOrEqualValue(waiverPiasters),
                ))
              .write(
            CustomerInstallmentsCompanion(
              remainingPiasters: Value(txNewRemaining),
              status: Value(newStatus),
              updatedAt: Value(now),
            ),
          );
          if (updatedRows == 0) {
            throw const _WaiverConflictException(
              'مبلغ الخصم أكبر من المتبقي الحالي في العقد',
            );
          }

          await _db.into(_db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: paymentId,
              branchId: branchId,
              customerInstallmentId: contractId,
              amountPiasters: waiverPiasters,
              paymentMethod: 'cash',
              paidAt: now,
              receiptNumber: const Value('INTEREST_WAIVER'),
              notes: Value('خصم سماح: $cleanReason'),
              recordedBy: userId,
              createdAt: now,
              updatedAt: now,
            ),
          );
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'waiver_discount',
        userId: userId,
        resolveOldValue: () => '$txOldRemaining',
        resolveNewValue: () => '$txNewRemaining',
        auditAction: 'installment_waiver_discount',
        payload: jsonEncode({
          'waiverPiasters': waiverPiasters,
          'reason': cleanReason,
        }),
      );
    } on _WaiverConflictException catch (e) {
      return Left(ServerFailure(e.message));
    }

    return getContract(contractId);
  }

  // ---------------------------------------------------------------------------
  // Payments
  // ---------------------------------------------------------------------------

  static bool _isDuplicateKeyError(Object e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('unique constraint failed') ||
        msg.contains('constraint_primarykey') ||
        msg.contains('sqlite_constraint') ||
        msg.contains('1555') ||
        msg.contains('2067');
  }

  @override
  Future<Either<Failure, InstallmentPaymentEntity>> recordPayment({
    required String contractId,
    required int amountPiasters,
    required String paymentMethod,
    String? receiptNumber,
    String? notes,
    required String pin,
    DateTime? paidAt,
    String? operationId,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    final trimmedOpId = operationId?.trim();
    final idempotencyKey = (trimmedOpId != null && trimmedOpId.isNotEmpty)
        ? 'idempotency.tx.$trimmedOpId'
        : null;
    final requestHash = '$contractId|$amountPiasters|$paymentMethod';
    if (idempotencyKey != null) {
      final existingMeta = await (_db.select(_db.appMeta)
            ..where((m) => m.key.equals(idempotencyKey)))
          .getSingleOrNull();
      if (existingMeta != null && existingMeta.value.trim().isNotEmpty) {
        final decoded =
            jsonDecode(existingMeta.value) as Map<String, dynamic>;
        final storedHash = decoded['requestHash'] as String?;
        if (storedHash != null && storedHash != requestHash) {
          return const Left(
            ServerFailure('مفتاح العملية (operationId) مستخدم مسبقاً لبيانات دفع مختلفة'),
          );
        }
        final prevPaymentId = decoded['paymentId'] as String?;
        if (prevPaymentId != null && prevPaymentId.isNotEmpty) {
          final prevRow = await (_db.select(_db.installmentPayments)
                ..where((p) => p.id.equals(prevPaymentId)))
              .getSingleOrNull();
          if (prevRow != null) {
            return Right(_mapPayment(prevRow));
          }
        }
      }
    }

    final pinResult = await _pinService.verifyPin(pin: pin, operation: 'record_payment');
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    if (amountPiasters <= 0) {
      return const Left(ServerFailure('مبلغ الدفعة يجب أن يكون أكبر من صفر'));
    }
    if (paymentMethod != 'cash' && paymentMethod != 'card') {
      return const Left(ServerFailure('طريقة الدفع غير صالحة'));
    }

    final paymentId = const Uuid().v4();
    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'unknown';
    final now = DateTime.now();
    final effectivePaidAt = paidAt ?? now;
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final activeShift = await _getActiveShift();

    final payment = InstallmentPaymentEntity(
      id: paymentId,
      branchId: branchId,
      customerInstallmentId: contractId,
      amountPiasters: amountPiasters,
      paymentMethod: paymentMethod,
      paidAt: effectivePaidAt,
      receiptNumber: receiptNumber,
      notes: notes,
      recordedBy: userId,
      createdAt: now,
      updatedAt: now,
    );

    InstallmentPaymentEntity? idempotentExisting;
    var txOldRemaining = 0;
    var txNewRemaining = 0;

    try {
      await _txWriter.write(
        writeFn: () async {
          if (idempotencyKey != null) {
            try {
              await _db.into(_db.appMeta).insert(
                    AppMetaCompanion.insert(
                      key: idempotencyKey,
                      value: jsonEncode({
                        'type': 'installment_payment',
                        'paymentId': paymentId,
                        'requestHash': requestHash,
                        'contractId': contractId,
                        'amountPiasters': amountPiasters,
                        'createdAt': now.toIso8601String(),
                      }),
                      updatedAt: now,
                    ),
                    mode: InsertMode.insert,
                  );
            } catch (e) {
              if (!_isDuplicateKeyError(e)) rethrow;
              final existingMeta = await (_db.select(_db.appMeta)
                    ..where((m) => m.key.equals(idempotencyKey)))
                  .getSingleOrNull();
              if (existingMeta != null &&
                  existingMeta.value.trim().isNotEmpty) {
                final decoded =
                    jsonDecode(existingMeta.value) as Map<String, dynamic>;
                final storedHash = decoded['requestHash'] as String?;
                if (storedHash != null && storedHash != requestHash) {
                  throw Exception(
                    'مفتاح العملية (operationId) مستخدم مسبقاً لبيانات دفع مختلفة.',
                  );
                }
                final prevPaymentId = decoded['paymentId'] as String?;
                if (prevPaymentId != null && prevPaymentId.isNotEmpty) {
                  final prevRow = await (_db.select(_db.installmentPayments)
                        ..where((p) => p.id.equals(prevPaymentId)))
                      .getSingleOrNull();
                  if (prevRow != null) {
                    idempotentExisting = _mapPayment(prevRow);
                    return;
                  }
                }
              }
              rethrow;
            }
          }

          final contract = await (_db.select(_db.customerInstallments)
                ..where(
                  (t) => t.id.equals(contractId) & t.deletedAt.isNull(),
                ))
              .getSingleOrNull();
          if (contract == null) {
            throw const _WaiverConflictException('العقد غير موجود');
          }
          if (contract.status == 'cancelled' ||
              contract.status == 'written_off') {
            throw const _WaiverConflictException(
              'لا يمكن تسجيل دفعة على عقد ملغى',
            );
          }
          if (contract.status == 'completed' ||
              contract.remainingPiasters <= 0) {
            throw const _WaiverConflictException(
              'العقد مكتمل بالكامل بالفعل',
            );
          }
          if (amountPiasters > contract.remainingPiasters) {
            throw _WaiverConflictException(
              'مبلغ الدفعة ($amountPiasters) يتجاوز المبلغ المتبقي (${contract.remainingPiasters})',
            );
          }

          txOldRemaining = contract.remainingPiasters;
          txNewRemaining = txOldRemaining - amountPiasters;
          final txNewStatus =
              txNewRemaining == 0 ? 'completed' : contract.status;

          final updatedRows = await (_db.update(_db.customerInstallments)
                ..where(
                  (t) =>
                      t.id.equals(contractId) &
                      t.deletedAt.isNull() &
                      t.remainingPiasters
                          .isBiggerOrEqualValue(amountPiasters) &
                      t.status.isNotIn(
                        const ['completed', 'cancelled', 'written_off'],
                      ),
                ))
              .write(
            CustomerInstallmentsCompanion(
              remainingPiasters: Value(txNewRemaining),
              status: Value(txNewStatus),
              updatedAt: Value(now),
            ),
          );
          if (updatedRows == 0) {
            throw const _WaiverConflictException(
              'تغير الرصيد المتبقي للعقد أثناء العملية، يرجى المحاولة مرة أخرى',
            );
          }

          await _db.into(_db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: paymentId,
              branchId: branchId,
              customerInstallmentId: contractId,
              amountPiasters: amountPiasters,
              paymentMethod: paymentMethod,
              paidAt: effectivePaidAt,
              receiptNumber: Value(receiptNumber),
              notes: Value(notes),
              recordedBy: userId,
              createdAt: now,
              updatedAt: now,
            ),
          );

          await _db.into(_db.cashMovements).insert(
            CashMovementsCompanion.insert(
              id: const Uuid().v4(),
              branchId: branchId,
              shiftId: Value(activeShift?.id),
              type: 'installment_payment',
              method: paymentMethod,
              direction: 'in',
              amountPiasters: amountPiasters,
              referenceId: Value(contractId),
              notes: Value(notes ?? 'سداد قسط ($paymentMethod)'),
              createdAt: nowSec,
              updatedAt: nowSec,
            ),
          );
        },
        branchId: branchId,
        entity: 'installment_payments',
        entityId: paymentId,
        operation: 'create',
        userId: userId,
        resolveOldValue: () => '$txOldRemaining',
        resolveNewValue: () => '$txNewRemaining',
        auditAction: 'installment_payment_recorded',
        payload: jsonEncode({
          'contractId': contractId,
          'amountPiasters': amountPiasters,
          'paymentMethod': paymentMethod,
          'shiftId': activeShift?.id,
        }),
      );
    } on _WaiverConflictException catch (e) {
      return Left(ServerFailure(e.message));
    }

    if (idempotentExisting != null) {
      return Right(idempotentExisting!);
    }
    return Right(payment);
  }

  @override
  Future<Either<Failure, BulkInstallmentPaymentResult>> recordBulkCustomerPayment({
    required String customerId,
    required int amountPiasters,
    required String paymentMethod,
    String? receiptNumber,
    String? notes,
    required String pin,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    final pinResult = await _pinService.verifyPin(pin: pin, operation: 'record_payment');
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    if (amountPiasters <= 0) {
      return const Left(ServerFailure('مبلغ الدفعة يجب أن يكون أكبر من صفر'));
    }
    if (paymentMethod != 'cash' && paymentMethod != 'card') {
      return const Left(ServerFailure('طريقة الدفع غير صالحة'));
    }

    final contracts = await (_db.select(_db.customerInstallments)
          ..where((t) =>
              t.customerId.equals(customerId) &
              t.deletedAt.isNull() &
              t.status.isNotIn(['completed', 'cancelled']) &
              t.remainingPiasters.isBiggerThanValue(0))
          ..orderBy([
            (t) => OrderingTerm.asc(t.startDate),
            (t) => OrderingTerm.asc(t.createdAt),
          ]))
        .get();

    if (contracts.isEmpty) {
      return const Left(ServerFailure('لا توجد عقود تقسيط نشطة أو مستحقة لهذا العميل'));
    }

    final totalRemaining = contracts.fold<int>(0, (sum, c) => sum + c.remainingPiasters);
    if (amountPiasters > totalRemaining) {
      return Left(ServerFailure(
        'المبلغ المدخل (${amountPiasters ~/ 100} ج.م) يتجاوز إجمالي ديون وأقساط العميل (${totalRemaining ~/ 100} ج.م)',
      ));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'unknown';
    final now = DateTime.now();
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final activeShift = await _getActiveShift();

    int remainingToAllocate = amountPiasters;
    final List<InstallmentPaymentEntity> createdPayments = [];

    await _txWriter.write(
      writeFn: () async {
        for (final contract in contracts) {
          if (remainingToAllocate <= 0) break;

          final payForThisContract = remainingToAllocate < contract.remainingPiasters
              ? remainingToAllocate
              : contract.remainingPiasters;
          remainingToAllocate -= payForThisContract;

          final paymentId = const Uuid().v4();
          final newContractRemaining = contract.remainingPiasters - payForThisContract;
          final newContractStatus = newContractRemaining == 0 ? 'completed' : contract.status;

          final payment = InstallmentPaymentEntity(
            id: paymentId,
            branchId: branchId,
            customerInstallmentId: contract.id,
            amountPiasters: payForThisContract,
            paymentMethod: paymentMethod,
            paidAt: now,
            receiptNumber: receiptNumber,
            notes: notes ?? 'سداد قسط مجمع للعميل',
            recordedBy: userId,
            createdAt: now,
            updatedAt: now,
          );
          createdPayments.add(payment);

          // 1. Insert installment payment
          await _db.into(_db.installmentPayments).insert(
            InstallmentPaymentsCompanion.insert(
              id: paymentId,
              branchId: branchId,
              customerInstallmentId: contract.id,
              amountPiasters: payForThisContract,
              paymentMethod: paymentMethod,
              paidAt: now,
              receiptNumber: Value(receiptNumber),
              notes: Value(notes ?? 'سداد قسط مجمع للعميل'),
              recordedBy: userId,
              createdAt: now,
              updatedAt: now,
            ),
          );

          // 2. Update contract
          await (_db.update(_db.customerInstallments)..where((t) => t.id.equals(contract.id))).write(
            CustomerInstallmentsCompanion(
              remainingPiasters: Value(newContractRemaining),
              status: Value(newContractStatus),
              updatedAt: Value(now),
            ),
          );

          // 3. Insert cash movement in drawer
          final shortContractId = contract.id.length > 8 ? contract.id.substring(0, 8) : contract.id;
          await _db.into(_db.cashMovements).insert(
            CashMovementsCompanion.insert(
              id: const Uuid().v4(),
              branchId: branchId,
              shiftId: Value(activeShift?.id),
              type: 'installment_payment',
              method: paymentMethod,
              direction: 'in',
              amountPiasters: payForThisContract,
              referenceId: Value(contract.id),
              notes: Value(notes ?? 'سداد قسط مجمع (عقد #$shortContractId)'),
              createdAt: nowSec,
              updatedAt: nowSec,
            ),
          );
        }
      },
      branchId: branchId,
      entity: 'installment_payments',
      entityId: customerId,
      operation: 'create_bulk',
      userId: userId,
      oldValue: null,
      newValue: '$amountPiasters',
      auditAction: 'installment_bulk_payment_recorded',
      payload: jsonEncode({
        'customerId': customerId,
        'totalAmountPiasters': amountPiasters,
        'affectedContracts': createdPayments.length,
        'shiftId': activeShift?.id,
      }),
    );

    return Right(BulkInstallmentPaymentResult(
      customerId: customerId,
      totalAmountPiasters: amountPiasters,
      affectedContractsCount: createdPayments.length,
      payments: createdPayments,
    ));
  }

  @override
  Future<Either<Failure, EarlySettlementOutcome>> settleContractEarly({
    required String contractId,
    required int waivedInterestPiasters,
    required String paymentMethod,
    String? notes,
    required String pin,
    DateTime? settledAt,
  }) async {
    if (!await _featureGate.isEnabled(FeatureKeys.installments)) {
      return Left(FeatureDisabledFailure(FeatureKeys.installments));
    }

    final pinResult = await _pinService.verifyPin(
      pin: pin,
      operation: 'early_settlement',
    );
    if (!pinResult.ok) {
      return Left(AuthFailure(pinResult.error ?? 'الرقم السري للمدير غير صحيح'));
    }

    if (paymentMethod != 'cash' && paymentMethod != 'card') {
      return const Left(ServerFailure('طريقة الدفع غير صالحة'));
    }
    if (waivedInterestPiasters < 0) {
      return const Left(ServerFailure('مبلغ إعفاء زيادة التقسيط لا يمكن أن يكون سالباً'));
    }

    final branchId = await _branchProvider.getBranchId();
    final user = await _auth.getCachedUser();
    final userId = user?.id ?? 'unknown';
    final now = DateTime.now();
    final effectiveSettledAt = settledAt ?? now;
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final activeShift = await _getActiveShift();

    InstallmentPaymentEntity? cashPayment;
    final cashPaymentId = const Uuid().v4();
    final waiverPaymentId = const Uuid().v4();
    final waiverNote = notes != null && notes.trim().isNotEmpty
        ? 'إعفاء سداد مبكر — ${notes.trim()}'
        : 'إعفاء سداد مبكر';
    final cashNote = notes != null && notes.trim().isNotEmpty
        ? 'سداد مبكر / تسوية نهائية — ${notes.trim()}'
        : 'سداد مبكر / تسوية نهائية للعقد';

    var txPreviousRemaining = 0;
    var txSettlementAmount = 0;

    try {
      await _txWriter.write(
        writeFn: () async {
          final contract = await (_db.select(_db.customerInstallments)
                ..where(
                  (t) => t.id.equals(contractId) & t.deletedAt.isNull(),
                ))
              .getSingleOrNull();
          if (contract == null) {
            throw const _WaiverConflictException('العقد غير موجود');
          }
          if (contract.status == 'cancelled' ||
              contract.status == 'written_off') {
            throw const _WaiverConflictException('لا يمكن تسوية عقد ملغي');
          }
          if (contract.status == 'completed' ||
              contract.remainingPiasters <= 0) {
            throw const _WaiverConflictException(
              'العقد مكتمل بالكامل بالفعل',
            );
          }

          // Calculate max waivable interest inside transaction
          final existingPayments = await (_db.select(_db.installmentPayments)
                ..where(
                  (t) =>
                      t.customerInstallmentId.equals(contractId) &
                      t.deletedAt.isNull(),
                ))
              .get();
          final paidTowardsScheduleCash = existingPayments
              .where(
                (p) =>
                    p.receiptNumber != 'DOWN_PAYMENT' &&
                    p.receiptNumber != 'INTEREST_WAIVER' &&
                    p.paymentMethod != 'waiver',
              )
              .fold<int>(0, (sum, p) => sum + p.amountPiasters);
          final minCashForPrincipal =
              (contract.principalPiasters - paidTowardsScheduleCash)
                  .clamp(0, contract.remainingPiasters);
          final maxWaivableInterest =
              (contract.remainingPiasters - minCashForPrincipal)
                  .clamp(0, contract.remainingPiasters);

          if (waivedInterestPiasters > maxWaivableInterest) {
            throw _WaiverConflictException(
              'مبلغ الإعفاء يتجاوز زيادة التقسيط المتبقية المسموح بإعفائها (${(maxWaivableInterest / 100).toStringAsFixed(2)} ج.م)',
            );
          }

          txPreviousRemaining = contract.remainingPiasters;
          txSettlementAmount = txPreviousRemaining - waivedInterestPiasters;

          // 1. Close contract atomically BEFORE inserting payments/movements
          final updatedRows = await (_db.update(_db.customerInstallments)
                ..where(
                  (t) =>
                      t.id.equals(contractId) &
                      t.deletedAt.isNull() &
                      t.remainingPiasters.isBiggerThanValue(0) &
                      t.status.isNotIn(
                        const ['completed', 'cancelled', 'written_off'],
                      ),
                ))
              .write(
            CustomerInstallmentsCompanion(
              remainingPiasters: const Value(0),
              status: const Value('completed'),
              updatedAt: Value(now),
            ),
          );
          if (updatedRows == 0) {
            throw const _WaiverConflictException(
              'العقد مكتمل بالكامل بالفعل',
            );
          }

          // 2. Record actual cash/card collected (and ONLY this amount enters cash_movements!)
          if (txSettlementAmount > 0) {
            cashPayment = InstallmentPaymentEntity(
              id: cashPaymentId,
              branchId: branchId,
              customerInstallmentId: contractId,
              amountPiasters: txSettlementAmount,
              paymentMethod: paymentMethod,
              paidAt: effectiveSettledAt,
              receiptNumber: 'EARLY_SETTLEMENT',
              notes: cashNote,
              recordedBy: userId,
              createdAt: now,
              updatedAt: now,
            );

            await _db.into(_db.installmentPayments).insert(
              InstallmentPaymentsCompanion.insert(
                id: cashPaymentId,
                branchId: branchId,
                customerInstallmentId: contractId,
                amountPiasters: txSettlementAmount,
                paymentMethod: paymentMethod,
                paidAt: effectiveSettledAt,
                receiptNumber: const Value('EARLY_SETTLEMENT'),
                notes: Value(cashNote),
                recordedBy: userId,
                createdAt: now,
                updatedAt: now,
              ),
            );

            await _db.into(_db.cashMovements).insert(
              CashMovementsCompanion.insert(
                id: const Uuid().v4(),
                branchId: branchId,
                shiftId: Value(activeShift?.id),
                type: 'installment_payment',
                method: paymentMethod,
                direction: 'in',
                amountPiasters: txSettlementAmount,
                referenceId: Value(contractId),
                notes: Value(cashNote),
                createdAt: nowSec,
                updatedAt: nowSec,
              ),
            );
          }

          // 3. Document waived interest in installment_payments (NO cash_movements row!)
          if (waivedInterestPiasters > 0) {
            await _db.into(_db.installmentPayments).insert(
              InstallmentPaymentsCompanion.insert(
                id: waiverPaymentId,
                branchId: branchId,
                customerInstallmentId: contractId,
                amountPiasters: waivedInterestPiasters,
                paymentMethod: paymentMethod,
                paidAt: effectiveSettledAt,
                receiptNumber: const Value('INTEREST_WAIVER'),
                notes: Value(waiverNote),
                recordedBy: userId,
                createdAt: now,
                updatedAt: now,
              ),
            );
          }
        },
        branchId: branchId,
        entity: 'customer_installments',
        entityId: contractId,
        operation: 'early_settlement',
        userId: userId,
        resolveOldValue: () => '$txPreviousRemaining',
        resolveNewValue: () => '0',
        auditAction: 'installment_early_settlement',
        payload: jsonEncode({
          'contractId': contractId,
          'waivedInterestPiasters': waivedInterestPiasters,
          'paymentMethod': paymentMethod,
          'settledAt': effectiveSettledAt.toIso8601String(),
          'shiftId': activeShift?.id,
        }),
      );
    } on _WaiverConflictException catch (e) {
      return Left(ServerFailure(e.message));
    }

    return Right(EarlySettlementOutcome(
      contractId: contractId,
      settlementAmountPiasters: txSettlementAmount,
      waivedInterestPiasters: waivedInterestPiasters,
      paymentMethod: paymentMethod,
      settledAt: effectiveSettledAt,
      cashPayment: cashPayment,
    ));
  }

  @override
  Future<Either<Failure, List<InstallmentPaymentEntity>>> listPayments(String contractId) async {
    final rows = await (_db.select(_db.installmentPayments)
      ..where((t) => t.customerInstallmentId.equals(contractId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.asc(t.paidAt)]))
      .get();
    return Right(rows.map(_mapPayment).toList());
  }

  @override
  Future<Either<Failure, Map<String, List<InstallmentPaymentEntity>>>>
      listPaymentsForContracts(List<String> contractIds) async {
    try {
      if (contractIds.isEmpty) return const Right({});
      final rows = await (_db.select(_db.installmentPayments)
            ..where((t) =>
                t.customerInstallmentId.isIn(contractIds) &
                t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.paidAt)]))
          .get();
      final map = <String, List<InstallmentPaymentEntity>>{};
      for (final row in rows) {
        map
            .putIfAbsent(row.customerInstallmentId, () => [])
            .add(_mapPayment(row));
      }
      return Right(map);
    } catch (e) {
      return Left(ServerFailure('فشل تحميل دفعات العقود: $e'));
    }
  }

  @override
  Future<Either<Failure, InstallmentSummary>> getSummary({DateTime? now}) async {
    try {
      final current = now ?? DateTime.now();
      final activeContracts = await (_db.select(_db.customerInstallments)
        ..where((t) => t.deletedAt.isNull() & t.status.equals('active')))
        .get();
      final totalOutstanding = activeContracts.fold<int>(0, (sum, c) => sum + c.remainingPiasters);

      final startOfMonth = DateTime(current.year, current.month, 1);
      final nextMonth = DateTime(current.year, current.month + 1, 1);
      final paymentsThisMonth = await (_db.select(_db.installmentPayments)
        ..where((t) =>
            t.deletedAt.isNull() &
            t.paidAt.isBiggerOrEqualValue(startOfMonth) &
            t.paidAt.isSmallerThanValue(nextMonth)))
        .get();
      final monthlyCollected = paymentsThisMonth
          .where((p) => p.receiptNumber != 'INTEREST_WAIVER')
          .fold<int>(0, (sum, p) => sum + p.amountPiasters);

      final rows = await (_db.select(_db.customerInstallments)
        ..where((t) => t.deletedAt.isNull() & t.status.isNotIn(['completed', 'cancelled', 'legal_case']) & t.remainingPiasters.isBiggerThanValue(0)))
        .get();
      final notes = await _loadPromissoryNotes();
      final overdueContracts = rows
        .map((r) => _mapContract(r, notes))
        .where((c) => c.statusAt(current) == 'overdue')
        .toList();
      final overdueTotal = overdueContracts.fold<int>(0, (sum, c) => sum + c.remainingPiasters);
      final overdueCount = overdueContracts.length;

      return Right(InstallmentSummary(
        totalOutstanding: totalOutstanding,
        monthlyCollected: monthlyCollected,
        overdueTotal: overdueTotal,
        overdueCount: overdueCount,
      ));
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Either<Failure, List<InstallmentScheduleEntry>> calculateSchedule({
    required int principalPiasters,
    required int durationMonths,
    required InstallmentInterestModel interestModel,
    required int interestValue,
    required int downPaymentPiasters,
    required DateTime startDate,
    int intervalDays = 0,
  }) {
    return InstallmentCalculator.calculateSchedule(
      principalPiasters: principalPiasters,
      durationMonths: durationMonths,
      interestModel: interestModel,
      interestValue: interestValue,
      downPaymentPiasters: downPaymentPiasters,
      startDate: startDate,
      intervalDays: intervalDays,
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  InstallmentPlanEntity _mapPlan(
    InstallmentPlan row, [
    Map<String, int>? intervalsMap,
  ]) =>
      InstallmentPlanEntity(
        id: row.id,
        branchId: row.branchId,
        name: row.name,
        description: row.description,
        durationMonths: row.durationMonths,
        intervalDays: intervalsMap?[row.id] ?? 0,
        downPaymentPiasters: row.downPaymentPiasters,
        interestBp: row.interestBp,
        isActive: row.isActive,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        deletedAt: row.deletedAt,
      );

  CustomerInstallmentEntity _mapContract(
    CustomerInstallment row, [
    Map<String, Map<String, dynamic>>? notesMap,
  ]) {
    final noteInfo = notesMap?[row.id];
    final bool hasNote = noteInfo?['hasNote'] != false;
    final bool noteDelivered = noteInfo?['delivered'] == true;
    final DateTime? noteDeliveredAt = noteInfo?['deliveredAt'] != null
        ? DateTime.tryParse(noteInfo!['deliveredAt'] as String)
        : null;

    final int intervalDays = (noteInfo?['intervalDays'] as num?)?.toInt() ?? 0;
    final rawReschedule = noteInfo?['reschedule'];
    final ContractRescheduleInfo? rescheduleInfo = rawReschedule is Map
        ? ContractRescheduleInfo.fromMap(Map<String, dynamic>.from(rawReschedule))
        : null;
    final String? contractNotes = noteInfo?['contractNotes'] as String?;
    final rawDeferrals = noteInfo?['deferrals'];
    final List<InstallmentDeferralRecord> deferrals = rawDeferrals is List
        ? rawDeferrals
            .whereType<Map>()
            .map((e) => InstallmentDeferralRecord.fromMap(Map<String, dynamic>.from(e)))
            .toList()
        : const [];
    final String? secondaryPhone = noteInfo?['secondaryPhone'] as String?;
    final String? guarantorName = noteInfo?['guarantorName'] as String?;
    final String? guarantorPhone = noteInfo?['guarantorPhone'] as String?;
    final String? productDescription = noteInfo?['productDescription'] as String?;
    final rawFirstDue = noteInfo?['firstDueDate'] as String?;
    final DateTime? firstDueDate =
        rawFirstDue != null ? DateTime.tryParse(rawFirstDue) : null;
    final String? statusOverride = noteInfo?['statusOverride'] as String?;
    final String effectiveStatus =
        (row.status == 'legal_case' || row.status == 'written_off')
            ? row.status
            : (statusOverride == 'legal_case' || statusOverride == 'written_off')
                ? statusOverride!
                : row.status;

    return CustomerInstallmentEntity(
      id: row.id,
      branchId: row.branchId,
      saleId: row.saleId,
      customerId: row.customerId,
      planId: row.planId,
      totalPiasters: row.totalPiasters,
      downPaymentPiasters: row.downPaymentPiasters,
      principalPiasters: row.principalPiasters,
      interestBp: row.interestBp,
      monthlyAmountPiasters: row.monthlyAmountPiasters,
      remainingPiasters: row.remainingPiasters,
      durationMonths: row.durationMonths,
      startDate: row.startDate,
      endDate: row.endDate,
      status: effectiveStatus,
      createdBy: row.createdBy,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      deletedAt: row.deletedAt,
      promissoryNoteDelivered: noteDelivered,
      promissoryNoteDeliveredAt: noteDeliveredAt,
      hasPromissoryNote: hasNote,
      intervalDays: intervalDays,
      rescheduleInfo: rescheduleInfo,
      contractNotes: contractNotes,
      deferrals: deferrals,
      secondaryPhone: secondaryPhone,
      guarantorName: guarantorName,
      guarantorPhone: guarantorPhone,
      productDescription: productDescription,
      firstDueDate: firstDueDate,
    );
  }

  InstallmentPaymentEntity _mapPayment(InstallmentPayment row) => InstallmentPaymentEntity(
        id: row.id,
        branchId: row.branchId,
        customerInstallmentId: row.customerInstallmentId,
        amountPiasters: row.amountPiasters,
        paymentMethod: row.paymentMethod,
        paidAt: row.paidAt,
        receiptNumber: row.receiptNumber,
        notes: row.notes,
        recordedBy: row.recordedBy,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        deletedAt: row.deletedAt,
      );

  Future<Shift?> _getActiveShift() async {
    return await (_db.select(_db.shifts)
          ..where((s) => s.closedAt.isNull() & s.deletedAt.isNull())
          ..orderBy([(s) => OrderingTerm.desc(s.openedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  @override
  Future<Either<Failure, CustomerCreditAssessment>> getCustomerCreditAssessment(
    String customerId, {
    DateTime? now,
  }) async {
    try {
      final contractsRes = await listContracts(customerId: customerId);
      if (contractsRes.isLeft()) {
        return Left(
          contractsRes.fold(
            (f) => f,
            (_) => const ServerFailure('تعذر تحميل عقود العميل'),
          ),
        );
      }
      final contracts = contractsRes.getOrElse(() => []);
      final paymentsByContract = <String, List<InstallmentPaymentEntity>>{};
      for (final c in contracts) {
        final payRes = await listPayments(c.id);
        paymentsByContract[c.id] = payRes.getOrElse(() => []);
      }
      return Right(
        CustomerCreditScore.evaluate(
          contracts: contracts,
          paymentsByContract: paymentsByContract,
          now: now,
        ),
      );
    } catch (e) {
      return Left(ServerFailure('تعذر تقييم السجل الائتماني للعميل: $e'));
    }
  }
}

class _WaiverConflictException implements Exception {
  final String message;
  const _WaiverConflictException(this.message);
}
