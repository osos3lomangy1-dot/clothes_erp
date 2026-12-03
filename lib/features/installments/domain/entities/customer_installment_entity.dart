import 'package:equatable/equatable.dart';

import '../services/installment_calculator.dart';

class PreservedInstallmentEntry extends Equatable {
  final int installmentNumber;
  final DateTime dueDate;
  final int amountPiasters;
  final int paidPiasters;
  final DateTime? paidAt;

  const PreservedInstallmentEntry({
    required this.installmentNumber,
    required this.dueDate,
    required this.amountPiasters,
    required this.paidPiasters,
    this.paidAt,
  });

  Map<String, dynamic> toMap() => {
        'installmentNumber': installmentNumber,
        'dueDate': dueDate.toIso8601String(),
        'amountPiasters': amountPiasters,
        'paidPiasters': paidPiasters,
        'paidAt': paidAt?.toIso8601String(),
      };

  factory PreservedInstallmentEntry.fromMap(Map<String, dynamic> map) {
    return PreservedInstallmentEntry(
      installmentNumber: (map['installmentNumber'] as num?)?.toInt() ?? 1,
      dueDate: DateTime.tryParse(map['dueDate'] as String? ?? '') ?? DateTime.now(),
      amountPiasters: (map['amountPiasters'] as num?)?.toInt() ?? 0,
      paidPiasters: (map['paidPiasters'] as num?)?.toInt() ?? 0,
      paidAt: map['paidAt'] != null ? DateTime.tryParse(map['paidAt'] as String) : null,
    );
  }

  @override
  List<Object?> get props => [
        installmentNumber,
        dueDate,
        amountPiasters,
        paidPiasters,
        paidAt,
      ];
}

class ContractRescheduleInfo extends Equatable {
  final DateTime rescheduledAt;
  final int previousRemainingPiasters;
  final int extensionFeePiasters;
  final int rescheduledRemainingPiasters;
  final int newInstallmentsCount;
  final int newIntervalDays;
  final DateTime newFirstDueDate;
  final List<PreservedInstallmentEntry> preservedPaidEntries;

  const ContractRescheduleInfo({
    required this.rescheduledAt,
    required this.previousRemainingPiasters,
    required this.extensionFeePiasters,
    required this.rescheduledRemainingPiasters,
    required this.newInstallmentsCount,
    required this.newIntervalDays,
    required this.newFirstDueDate,
    this.preservedPaidEntries = const [],
  });

  Map<String, dynamic> toMap() => {
        'rescheduledAt': rescheduledAt.toIso8601String(),
        'previousRemainingPiasters': previousRemainingPiasters,
        'extensionFeePiasters': extensionFeePiasters,
        'rescheduledRemainingPiasters': rescheduledRemainingPiasters,
        'newInstallmentsCount': newInstallmentsCount,
        'newIntervalDays': newIntervalDays,
        'newFirstDueDate': newFirstDueDate.toIso8601String(),
        'preservedPaidEntries': preservedPaidEntries.map((e) => e.toMap()).toList(),
      };

  factory ContractRescheduleInfo.fromMap(Map<String, dynamic> map) {
    final rawEntries = (map['preservedPaidEntries'] as List?) ?? const [];
    return ContractRescheduleInfo(
      rescheduledAt:
          DateTime.tryParse(map['rescheduledAt'] as String? ?? '') ?? DateTime.now(),
      previousRemainingPiasters:
          (map['previousRemainingPiasters'] as num?)?.toInt() ?? 0,
      extensionFeePiasters: (map['extensionFeePiasters'] as num?)?.toInt() ?? 0,
      rescheduledRemainingPiasters:
          (map['rescheduledRemainingPiasters'] as num?)?.toInt() ?? 0,
      newInstallmentsCount: (map['newInstallmentsCount'] as num?)?.toInt() ?? 1,
      newIntervalDays: (map['newIntervalDays'] as num?)?.toInt() ?? 0,
      newFirstDueDate:
          DateTime.tryParse(map['newFirstDueDate'] as String? ?? '') ?? DateTime.now(),
      preservedPaidEntries: rawEntries
          .whereType<Map>()
          .map((e) => PreservedInstallmentEntry.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
        rescheduledAt,
        previousRemainingPiasters,
        extensionFeePiasters,
        rescheduledRemainingPiasters,
        newInstallmentsCount,
        newIntervalDays,
        newFirstDueDate,
        preservedPaidEntries,
      ];
}

enum InstallmentDeferralMode {
  /// Shift this installment and all subsequent installments forward by 1 period.
  shiftRemaining,

  /// Move only this installment to after the last installment of the contract.
  moveToEnd,

  /// Lock a partially-paid installment at what was paid and add the unpaid
  /// remainder as a new installment after the last installment of the contract.
  carryRemainderToEnd,

  /// Lock a partially-paid installment at what was paid and merge the unpaid
  /// remainder onto the existing last installment of the contract.
  mergeRemainderIntoLast,

  /// Lock a partially-paid installment at what was paid and merge the unpaid
  /// remainder onto the immediately following installment of the contract.
  mergeRemainderIntoNext,

  /// Defer only this installment to a user-selected custom due date.
  customDate,
}

class InstallmentDeferralRecord extends Equatable {
  final int installmentNumber;
  final InstallmentDeferralMode mode;
  final String reason;
  final DateTime deferredAt;
  final DateTime originalDueDate;
  final DateTime newDueDate;
  final int? paidBeforeDeferralPiasters;

  const InstallmentDeferralRecord({
    required this.installmentNumber,
    required this.mode,
    required this.reason,
    required this.deferredAt,
    required this.originalDueDate,
    required this.newDueDate,
    this.paidBeforeDeferralPiasters,
  });

  Map<String, dynamic> toMap() => {
        'installmentNumber': installmentNumber,
        'mode': mode.name,
        'reason': reason,
        'deferredAt': deferredAt.toIso8601String(),
        'originalDueDate': originalDueDate.toIso8601String(),
        'newDueDate': newDueDate.toIso8601String(),
        if (paidBeforeDeferralPiasters != null)
          'paidBeforeDeferralPiasters': paidBeforeDeferralPiasters,
      };

  factory InstallmentDeferralRecord.fromMap(Map<String, dynamic> map) {
    final modeStr = map['mode'] as String? ?? 'shiftRemaining';
    final mode = InstallmentDeferralMode.values.firstWhere(
      (m) => m.name == modeStr,
      orElse: () => InstallmentDeferralMode.shiftRemaining,
    );
    return InstallmentDeferralRecord(
      installmentNumber: (map['installmentNumber'] as num?)?.toInt() ?? 1,
      mode: mode,
      reason: map['reason'] as String? ?? '',
      deferredAt:
          DateTime.tryParse(map['deferredAt'] as String? ?? '') ?? DateTime.now(),
      originalDueDate:
          DateTime.tryParse(map['originalDueDate'] as String? ?? '') ??
              DateTime.now(),
      newDueDate:
          DateTime.tryParse(map['newDueDate'] as String? ?? '') ?? DateTime.now(),
      paidBeforeDeferralPiasters:
          (map['paidBeforeDeferralPiasters'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
        installmentNumber,
        mode,
        reason,
        deferredAt,
        originalDueDate,
        newDueDate,
        paidBeforeDeferralPiasters,
      ];
}

class CustomerInstallmentEntity extends Equatable {
  final String id;
  final String branchId;
  final String saleId;
  final String customerId;
  final String? planId;
  final int totalPiasters;
  final int downPaymentPiasters;
  final int principalPiasters;
  final int interestBp;
  final int monthlyAmountPiasters;
  final int remainingPiasters;
  final int durationMonths;
  final DateTime startDate;
  final DateTime endDate;
  final String status;
  final String createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final bool promissoryNoteDelivered;
  final DateTime? promissoryNoteDeliveredAt;
  final bool hasPromissoryNote;
  final int intervalDays; // 0 = monthly (calendar months), > 0 = custom days
  final ContractRescheduleInfo? rescheduleInfo;
  final String? contractNotes;
  final List<InstallmentDeferralRecord> deferrals;
  final String? secondaryPhone;
  final String? guarantorName;
  final String? guarantorPhone;
  final String? productDescription;
  final DateTime? firstDueDate;

  const CustomerInstallmentEntity({
    required this.id,
    required this.branchId,
    required this.saleId,
    required this.customerId,
    this.planId,
    required this.totalPiasters,
    required this.downPaymentPiasters,
    required this.principalPiasters,
    required this.interestBp,
    required this.monthlyAmountPiasters,
    required this.remainingPiasters,
    required this.durationMonths,
    required this.startDate,
    required this.endDate,
    required this.status,
    required this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.promissoryNoteDelivered = false,
    this.promissoryNoteDeliveredAt,
    this.hasPromissoryNote = true,
    this.intervalDays = 0,
    this.rescheduleInfo,
    this.contractNotes,
    this.deferrals = const [],
    this.secondaryPhone,
    this.guarantorName,
    this.guarantorPhone,
    this.productDescription,
    this.firstDueDate,
  });

  String statusAt(DateTime now) {
    if (status == 'completed' || status == 'cancelled') return status;
    if (status == 'written_off' || status == 'cancelled_bad_debt') return status;
    if (remainingPiasters <= 0) return 'completed';
    if (status == 'legal_case') return status;
    if (now.isAfter(endDate)) return 'overdue';
    return 'active';
  }

  /// Calculates the due date of the next pending installment schedule item.
  DateTime? get nextDueDate {
    if (remainingPiasters <= 0) return null;
    if (status == 'completed' || status == 'cancelled') return null;
    if (deferrals.isNotEmpty) {
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: this,
        payments: const [],
      );
      if (built.schedule.isNotEmpty) {
        final totalSchedule = built.schedule.fold<int>(
          0,
          (sum, e) => sum + e.amountPiasters,
        );
        final paidTowardsSchedule =
            (totalSchedule - remainingPiasters).clamp(0, totalSchedule);
        var running = 0;
        for (final entry in built.schedule) {
          running += entry.amountPiasters;
          if (running > paidTowardsSchedule) {
            return entry.dueDate;
          }
        }
        return built.schedule.last.dueDate;
      }
    }
    if (rescheduleInfo != null) {
      final resched = rescheduleInfo!;
      final totalNew = resched.rescheduledRemainingPiasters;
      final paidAfter = (totalNew - remainingPiasters).clamp(0, totalNew);
      final paidNewCount = (monthlyAmountPiasters > 0)
          ? (paidAfter ~/ monthlyAmountPiasters)
          : 0;
      final nextIndex = paidNewCount.clamp(0, resched.newInstallmentsCount - 1);
      if (nextIndex == 0) return resched.newFirstDueDate;
      return InstallmentCalculator.addInstallmentInterval(
        resched.newFirstDueDate,
        nextIndex,
        intervalDays: resched.newIntervalDays,
      );
    }
    if (monthlyAmountPiasters <= 0) return endDate;
    final scheduledTotal =
        principalPiasters + (principalPiasters * interestBp / 10000).round();
    final paidTowardsSchedule =
        (scheduledTotal - remainingPiasters).clamp(0, scheduledTotal);
    final paidCount =
        (paidTowardsSchedule > 0) ? (paidTowardsSchedule ~/ monthlyAmountPiasters) : 0;
    final nextMonthIndex = (paidCount + 1).clamp(1, durationMonths);
    if (firstDueDate != null) {
      if (nextMonthIndex == 1) return firstDueDate!;
      return InstallmentCalculator.addInstallmentInterval(
        firstDueDate!,
        nextMonthIndex - 1,
        intervalDays: intervalDays,
      );
    }
    return InstallmentCalculator.addInstallmentInterval(
      startDate,
      nextMonthIndex,
      intervalDays: intervalDays,
    );
  }

  CustomerInstallmentEntity copyWith({
    String? id,
    String? branchId,
    String? saleId,
    String? customerId,
    String? planId,
    int? totalPiasters,
    int? downPaymentPiasters,
    int? principalPiasters,
    int? interestBp,
    int? monthlyAmountPiasters,
    int? remainingPiasters,
    int? durationMonths,
    DateTime? startDate,
    DateTime? endDate,
    String? status,
    String? createdBy,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool? promissoryNoteDelivered,
    DateTime? promissoryNoteDeliveredAt,
    bool? hasPromissoryNote,
    int? intervalDays,
    ContractRescheduleInfo? rescheduleInfo,
    String? contractNotes,
    List<InstallmentDeferralRecord>? deferrals,
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
    String? productDescription,
    DateTime? firstDueDate,
  }) {
    return CustomerInstallmentEntity(
      id: id ?? this.id,
      branchId: branchId ?? this.branchId,
      saleId: saleId ?? this.saleId,
      customerId: customerId ?? this.customerId,
      planId: planId ?? this.planId,
      totalPiasters: totalPiasters ?? this.totalPiasters,
      downPaymentPiasters: downPaymentPiasters ?? this.downPaymentPiasters,
      principalPiasters: principalPiasters ?? this.principalPiasters,
      interestBp: interestBp ?? this.interestBp,
      monthlyAmountPiasters: monthlyAmountPiasters ?? this.monthlyAmountPiasters,
      remainingPiasters: remainingPiasters ?? this.remainingPiasters,
      durationMonths: durationMonths ?? this.durationMonths,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      status: status ?? this.status,
      createdBy: createdBy ?? this.createdBy,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      promissoryNoteDelivered: promissoryNoteDelivered ?? this.promissoryNoteDelivered,
      promissoryNoteDeliveredAt: promissoryNoteDeliveredAt ?? this.promissoryNoteDeliveredAt,
      hasPromissoryNote: hasPromissoryNote ?? this.hasPromissoryNote,
      intervalDays: intervalDays ?? this.intervalDays,
      rescheduleInfo: rescheduleInfo ?? this.rescheduleInfo,
      contractNotes: contractNotes ?? this.contractNotes,
      deferrals: deferrals ?? this.deferrals,
      secondaryPhone: secondaryPhone ?? this.secondaryPhone,
      guarantorName: guarantorName ?? this.guarantorName,
      guarantorPhone: guarantorPhone ?? this.guarantorPhone,
      productDescription: productDescription ?? this.productDescription,
      firstDueDate: firstDueDate ?? this.firstDueDate,
    );
  }

  @override
  List<Object?> get props => [
        id,
        branchId,
        saleId,
        customerId,
        planId,
        totalPiasters,
        downPaymentPiasters,
        principalPiasters,
        interestBp,
        monthlyAmountPiasters,
        remainingPiasters,
        durationMonths,
        startDate,
        endDate,
        status,
        createdBy,
        createdAt,
        updatedAt,
        deletedAt,
        promissoryNoteDelivered,
        promissoryNoteDeliveredAt,
        hasPromissoryNote,
        intervalDays,
        rescheduleInfo,
        contractNotes,
        deferrals,
        secondaryPhone,
        guarantorName,
        guarantorPhone,
        productDescription,
        firstDueDate,
      ];
}
