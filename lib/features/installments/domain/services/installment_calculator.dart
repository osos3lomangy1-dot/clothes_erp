import 'package:dartz/dartz.dart';

import '../../../../core/errors/failures.dart';
import '../entities/customer_installment_entity.dart';
import '../entities/installment_payment_entity.dart';
import '../entities/installment_schedule_entry.dart';

enum InstallmentInterestModel { fixed, percentTotal, percentMonthly }

enum EarlySettlementMode {
  /// Waive 100% of remaining interest (e.g. customer pays cash within grace period).
  fullWaiver,

  /// Charge interest proportionally for actual elapsed/used months only.
  proportionalMonths,

  /// Recalculate interest using another plan's rate (basis points on financed principal).
  alternatePlan,

  /// Manager enters a custom waived interest amount (capped at max waivable interest).
  customWaiver,
}

/// Pure calculation breakdown for early contract settlement (السداد المبكر).
class EarlySettlementCalculation {
  final int financedPrincipalPiasters;
  final int totalContractInterestPiasters;
  final int paidTowardsSchedulePiasters;
  final int currentRemainingPiasters;
  final int maxWaivableInterestPiasters;
  final int applicableInterestPiasters;
  final int waivedInterestPiasters;
  final int settlementAmountPiasters;
  final int elapsedDays;
  final int suggestedUsedMonths;
  final bool isWithinGracePeriod;

  const EarlySettlementCalculation({
    required this.financedPrincipalPiasters,
    required this.totalContractInterestPiasters,
    required this.paidTowardsSchedulePiasters,
    required this.currentRemainingPiasters,
    required this.maxWaivableInterestPiasters,
    required this.applicableInterestPiasters,
    required this.waivedInterestPiasters,
    required this.settlementAmountPiasters,
    required this.elapsedDays,
    required this.suggestedUsedMonths,
    required this.isWithinGracePeriod,
  });
}

/// Allocation state for a single scheduled installment after applying all
/// chronological contract payments.
///
/// Overpayment rule:
/// - Each payment first covers the earliest unpaid installment in chronological order.
/// - Any excess above that installment rolls to the LAST unpaid installment(s)
///   from the end of the schedule backwards, leaving intermediate months intact.
class InstallmentScheduleAllocation {
  final InstallmentScheduleEntry entry;
  final int paidRegularPiasters;
  final int paidFromExcessPiasters;
  final DateTime? paidAt;

  const InstallmentScheduleAllocation({
    required this.entry,
    required this.paidRegularPiasters,
    required this.paidFromExcessPiasters,
    required this.paidAt,
  });

  int get totalPaidPiasters => paidRegularPiasters + paidFromExcessPiasters;

  int get remainingPiasters {
    final rem = entry.amountPiasters - totalPaidPiasters;
    return rem < 0 ? 0 : rem;
  }

  bool get isPaid => remainingPiasters <= 0;

  bool get hasExcessCarryOver => paidFromExcessPiasters > 0;

  bool get isPartiallyPaid => !isPaid && totalPaidPiasters > 0;

  bool get isPaidOnlyFromExcess =>
      isPaid && paidRegularPiasters == 0 && paidFromExcessPiasters > 0;

  /// Day difference between actual payment date and due date (date-only):
  /// negative = paid early, 0 = paid on exact due date, positive = paid late.
  int? get daysFromDueDate {
    if (paidAt == null) return null;
    final paidDay = DateTime(paidAt!.year, paidAt!.month, paidAt!.day);
    final dueDay = DateTime(
      entry.dueDate.year,
      entry.dueDate.month,
      entry.dueDate.day,
    );
    return paidDay.difference(dueDay).inDays;
  }
}

class InstallmentCalculator {
  const InstallmentCalculator();

  /// Safely adds [months] to [date], clamping the day to the last day of the
  /// target month (e.g. Jan 31 + 1 month => Feb 28/29 instead of Mar 3).
  static DateTime addMonths(DateTime date, int months) {
    final totalMonths = date.year * 12 + (date.month - 1) + months;
    final targetYear = totalMonths ~/ 12;
    final targetMonth = (totalMonths % 12) + 1;
    final lastDayOfMonth = DateTime(targetYear, targetMonth + 1, 0).day;
    final targetDay = date.day <= lastDayOfMonth ? date.day : lastDayOfMonth;
    return DateTime(targetYear, targetMonth, targetDay);
  }

  /// Computes the due date for installment [index] (1-based).
  /// When [intervalDays] <= 0, uses calendar months ([addMonths]).
  /// When [intervalDays] > 0 (e.g., 7 = weekly, 10 = every 10 days),
  /// adds [index * intervalDays] days.
  static DateTime addInstallmentInterval(
    DateTime date,
    int index, {
    int intervalDays = 0,
  }) {
    if (intervalDays > 0) {
      final base = DateTime(date.year, date.month, date.day);
      return base.add(Duration(days: index * intervalDays));
    }
    return addMonths(date, index);
  }

  static String formatIntervalLabel(int intervalDays) {
    if (intervalDays <= 0) return 'شهري';
    if (intervalDays == 7) return 'أسبوعي (كل 7 أيام)';
    if (intervalDays == 15) return 'نصف شهري (كل 15 يوم)';
    return 'كل $intervalDays يوم';
  }

  static Either<Failure, List<InstallmentScheduleEntry>> calculateSchedule({
    required int principalPiasters,
    required int durationMonths,
    required InstallmentInterestModel interestModel,
    required int interestValue,
    required int downPaymentPiasters,
    required DateTime startDate,
    int intervalDays = 0,
    DateTime? firstDueDate,
  }) {
    if (durationMonths < 1) {
      return const Left(ServerFailure('durationMonths must be >= 1'));
    }
    if (principalPiasters < 0 ||
        downPaymentPiasters < 0 ||
        interestValue < 0 ||
        downPaymentPiasters > principalPiasters) {
      return const Left(
        ServerFailure('invalid installment calculation inputs'),
      );
    }

    final financedPrincipal = principalPiasters - downPaymentPiasters;
    final totalInterest = _totalInterestPiasters(
      financedPrincipal: financedPrincipal,
      durationMonths: durationMonths,
      interestModel: interestModel,
      interestValue: interestValue,
      intervalDays: intervalDays,
    );
    if (totalInterest < 0) {
      return const Left(ServerFailure('invalid interest'));
    }

    final baseInterest = totalInterest ~/ durationMonths;
    final basePrincipal = financedPrincipal ~/ durationMonths;

    var allocatedPrincipal = 0;
    var allocatedInterest = 0;
    final entries = <InstallmentScheduleEntry>[];
    for (var i = 1; i <= durationMonths; i++) {
      final isLast = i == durationMonths;
      final interestPart = isLast
          ? (totalInterest - allocatedInterest)
          : baseInterest;
      final principalPart = isLast
          ? (financedPrincipal - allocatedPrincipal)
          : basePrincipal;
      final amount = principalPart + interestPart;
      allocatedInterest += interestPart;
      allocatedPrincipal += principalPart;
      entries.add(
        InstallmentScheduleEntry(
          installmentNumber: i,
          dueDate: firstDueDate != null
              ? (i == 1
                    ? firstDueDate
                    : addInstallmentInterval(
                        firstDueDate,
                        i - 1,
                        intervalDays: intervalDays,
                      ))
              : addInstallmentInterval(
                  startDate,
                  i,
                  intervalDays: intervalDays,
                ),
          amountPiasters: amount,
          principalComponentPiasters: principalPart,
          interestComponentPiasters: interestPart,
        ),
      );
    }
    return Right(entries);
  }

  /// Allocates non-down-payment installment payments onto [schedule]:
  /// 1. Each payment covers the earliest unpaid installment first.
  /// 2. Any excess above that installment is carried over to the LAST unpaid
  ///    installment(s) from the end of the schedule backwards.
  /// 3. The actual [InstallmentPaymentEntity.paidAt] date is recorded on every
  ///    installment affected (whether paid before, on, or after its due date).
  static List<InstallmentScheduleAllocation> allocatePaymentsToSchedule({
    required List<InstallmentScheduleEntry> schedule,
    required List<InstallmentPaymentEntity> payments,
  }) {
    final n = schedule.length;
    if (n == 0) return const [];

    final paidRegular = List<int>.filled(n, 0);
    final paidExcess = List<int>.filled(n, 0);
    final lastPaidAt = List<DateTime?>.filled(n, null);

    int remainingFor(int idx) =>
        schedule[idx].amountPiasters - (paidRegular[idx] + paidExcess[idx]);

    final installmentPayments =
        payments
            .where(
              (p) => p.receiptNumber != 'DOWN_PAYMENT' && p.amountPiasters > 0,
            )
            .toList()
          ..sort((a, b) => a.paidAt.compareTo(b.paidAt));

    for (final payment in installmentPayments) {
      var left = payment.amountPiasters;
      if (left <= 0) continue;

      // 1. Cover the earliest unpaid installment in chronological order
      var firstUnpaid = -1;
      for (var i = 0; i < n; i++) {
        if (remainingFor(i) > 0) {
          firstUnpaid = i;
          break;
        }
      }
      if (firstUnpaid == -1) break;

      final neededCurrent = remainingFor(firstUnpaid);
      final applyCurrent = left < neededCurrent ? left : neededCurrent;
      paidRegular[firstUnpaid] += applyCurrent;
      lastPaidAt[firstUnpaid] = payment.paidAt;
      left -= applyCurrent;

      // 2. Roll any excess either forward to the next installment(s) when
      // tagged with [EXCESS_TO_NEXT], or backwards to the LAST unpaid
      // installment(s) by default.
      final excessToNext = (payment.notes ?? '').contains('[EXCESS_TO_NEXT]');
      if (excessToNext) {
        for (var j = firstUnpaid + 1; j < n && left > 0; j++) {
          final neededNext = remainingFor(j);
          if (neededNext <= 0) continue;
          final applyNext = left < neededNext ? left : neededNext;
          paidExcess[j] += applyNext;
          lastPaidAt[j] = payment.paidAt;
          left -= applyNext;
        }
      } else {
        for (var j = n - 1; j > firstUnpaid && left > 0; j--) {
          final neededTail = remainingFor(j);
          if (neededTail <= 0) continue;
          final applyTail = left < neededTail ? left : neededTail;
          paidExcess[j] += applyTail;
          lastPaidAt[j] = payment.paidAt;
          left -= applyTail;
        }
      }
    }

    return List<InstallmentScheduleAllocation>.generate(
      n,
      (i) => InstallmentScheduleAllocation(
        entry: schedule[i],
        paidRegularPiasters: paidRegular[i],
        paidFromExcessPiasters: paidExcess[i],
        paidAt: lastPaidAt[i],
      ),
    );
  }

  /// Computes early settlement payoff & interest waiver without dropping below
  /// the original financed principal (cash price minus down payment).
  static EarlySettlementCalculation calculateEarlySettlement({
    required int financedPrincipalPiasters,
    required int totalContractInterestPiasters,
    required int paidTowardsSchedulePiasters,
    required int currentRemainingPiasters,
    required int durationMonths,
    required DateTime startDate,
    required DateTime settlementDate,
    required EarlySettlementMode mode,
    int? usedMonthsOverride,
    int? alternatePlanInterestBp,
    int? customWaiverPiasters,
    int gracePeriodDays = 14,
  }) {
    final startDay = DateTime(startDate.year, startDate.month, startDate.day);
    final settleDay = DateTime(
      settlementDate.year,
      settlementDate.month,
      settlementDate.day,
    );
    final elapsedDays = settleDay.difference(startDay).inDays.clamp(0, 100000);
    final isWithinGrace = elapsedDays <= gracePeriodDays;

    // Suggested elapsed months (at least 1 if past grace period, clamped to durationMonths)
    int rawMonths =
        (settleDay.year - startDay.year) * 12 +
        (settleDay.month - startDay.month);
    if (settleDay.day > startDay.day) {
      rawMonths += 1;
    }
    final safeDuration = durationMonths < 1 ? 1 : durationMonths;
    final suggestedUsedMonths = isWithinGrace
        ? 0
        : rawMonths.clamp(1, safeDuration);

    // Minimum cash required so total paid never drops below financedPrincipal (original cash balance)
    final minCashForPrincipal =
        (financedPrincipalPiasters - paidTowardsSchedulePiasters).clamp(
          0,
          currentRemainingPiasters,
        );
    final maxWaivableInterest = (currentRemainingPiasters - minCashForPrincipal)
        .clamp(0, currentRemainingPiasters);

    int applicableInterest;
    int settlementAmount;
    int waivedInterest;

    switch (mode) {
      case EarlySettlementMode.fullWaiver:
        applicableInterest = 0;
        waivedInterest = maxWaivableInterest;
        settlementAmount = currentRemainingPiasters - waivedInterest;
        break;

      case EarlySettlementMode.proportionalMonths:
        final months =
            (usedMonthsOverride ??
                    (suggestedUsedMonths > 0 ? suggestedUsedMonths : 1))
                .clamp(0, safeDuration);
        applicableInterest =
            (totalContractInterestPiasters * months) ~/ safeDuration;
        final desiredTotal = financedPrincipalPiasters + applicableInterest;
        settlementAmount = (desiredTotal - paidTowardsSchedulePiasters).clamp(
          minCashForPrincipal,
          currentRemainingPiasters,
        );
        waivedInterest = currentRemainingPiasters - settlementAmount;
        break;

      case EarlySettlementMode.alternatePlan:
        final bp = (alternatePlanInterestBp ?? 0).clamp(0, 10000);
        applicableInterest = (financedPrincipalPiasters * bp) ~/ 10000;
        final desiredTotal = financedPrincipalPiasters + applicableInterest;
        settlementAmount = (desiredTotal - paidTowardsSchedulePiasters).clamp(
          minCashForPrincipal,
          currentRemainingPiasters,
        );
        waivedInterest = currentRemainingPiasters - settlementAmount;
        break;

      case EarlySettlementMode.customWaiver:
        waivedInterest = (customWaiverPiasters ?? 0).clamp(
          0,
          maxWaivableInterest,
        );
        settlementAmount = currentRemainingPiasters - waivedInterest;
        applicableInterest = (totalContractInterestPiasters - waivedInterest)
            .clamp(0, totalContractInterestPiasters);
        break;
    }

    return EarlySettlementCalculation(
      financedPrincipalPiasters: financedPrincipalPiasters,
      totalContractInterestPiasters: totalContractInterestPiasters,
      paidTowardsSchedulePiasters: paidTowardsSchedulePiasters,
      currentRemainingPiasters: currentRemainingPiasters,
      maxWaivableInterestPiasters: maxWaivableInterest,
      applicableInterestPiasters: applicableInterest,
      waivedInterestPiasters: waivedInterest,
      settlementAmountPiasters: settlementAmount,
      elapsedDays: elapsedDays,
      suggestedUsedMonths: suggestedUsedMonths,
      isWithinGracePeriod: isWithinGrace,
    );
  }

  static int _totalInterestPiasters({
    required int financedPrincipal,
    required int durationMonths,
    required InstallmentInterestModel interestModel,
    required int interestValue,
    int intervalDays = 0,
  }) {
    switch (interestModel) {
      case InstallmentInterestModel.fixed:
        return interestValue;
      case InstallmentInterestModel.percentTotal:
        // interestValue = basis points of financed remaining amount (e.g. 1000 = 10%)
        return (financedPrincipal * interestValue) ~/ 10000;
      case InstallmentInterestModel.percentMonthly:
        // When intervalDays > 0, use pure integer arithmetic with half-up
        // rounding to nearest piaster:
        // ((financedPrincipal * interestValue * durationMonths * intervalDays) + 150000) ~/ 300000
        if (intervalDays > 0) {
          return ((financedPrincipal *
                      interestValue *
                      durationMonths *
                      intervalDays) +
                  150000) ~/
              300000;
        }
        // interestValue = basis points per month applied to financed principal over duration
        return (financedPrincipal * interestValue * durationMonths) ~/ 10000;
    }
  }

  /// Generates schedule entries for the rescheduled portion of a contract.
  static Either<Failure, List<InstallmentScheduleEntry>>
  calculateRescheduledSchedule({
    required int remainingPiasters,
    int extensionFeePiasters = 0,
    required int installmentsCount,
    required DateTime firstDueDate,
    int intervalDays = 0,
    int startInstallmentNumber = 1,
  }) {
    if (installmentsCount < 1) {
      return const Left(
        ServerFailure('عدد الأقساط الجديدة يجب أن يكون 1 على الأقل'),
      );
    }
    if (remainingPiasters < 0 || extensionFeePiasters < 0) {
      return const Left(ServerFailure('قيم إعادة الجدولة غير صالحة'));
    }

    final basePrincipal = remainingPiasters ~/ installmentsCount;
    final baseFee = extensionFeePiasters ~/ installmentsCount;
    var allocatedPrincipal = 0;
    var allocatedFee = 0;

    final firstDueNormalized = DateTime(
      firstDueDate.year,
      firstDueDate.month,
      firstDueDate.day,
    );
    final entries = <InstallmentScheduleEntry>[];

    for (var idx = 0; idx < installmentsCount; idx++) {
      final isLast = idx == installmentsCount - 1;
      final principalPart = isLast
          ? (remainingPiasters - allocatedPrincipal)
          : basePrincipal;
      final feePart = isLast ? (extensionFeePiasters - allocatedFee) : baseFee;
      allocatedPrincipal += principalPart;
      allocatedFee += feePart;

      final dueDate = idx == 0
          ? firstDueNormalized
          : addInstallmentInterval(
              firstDueNormalized,
              idx,
              intervalDays: intervalDays,
            );

      entries.add(
        InstallmentScheduleEntry(
          installmentNumber: startInstallmentNumber + idx,
          dueDate: dueDate,
          amountPiasters: principalPart + feePart,
          principalComponentPiasters: principalPart,
          interestComponentPiasters: feePart,
        ),
      );
    }

    return Right(entries);
  }

  /// Builds the full schedule and payment allocations for a contract,
  /// preserving pre-reschedule paid installments intact if rescheduled.
  static ({
    List<InstallmentScheduleEntry> schedule,
    List<InstallmentScheduleAllocation> allocations,
    int totalContractInterestPiasters,
    int paidTowardsScheduleCashPiasters,
  })
  buildScheduleWithReschedule({
    required CustomerInstallmentEntity contract,
    required List<InstallmentPaymentEntity> payments,
  }) {
    final hasEarlySettlement = payments.any(
      (p) => p.receiptNumber == 'EARLY_SETTLEMENT',
    );
    final cashOnlyPayments = payments
        .where(
          (p) =>
              p.receiptNumber != 'DOWN_PAYMENT' &&
              p.receiptNumber != 'INTEREST_WAIVER' &&
              p.paymentMethod != 'waiver',
        )
        .toList();
    final nonDownPaymentsTotal = payments
        .where((p) => p.receiptNumber != 'DOWN_PAYMENT')
        .fold<int>(0, (sum, p) => sum + p.amountPiasters);
    final paidTowardsScheduleCash = cashOnlyPayments.fold<int>(
      0,
      (sum, p) => sum + p.amountPiasters,
    );

    final resched = contract.rescheduleInfo;
    if (resched == null && !hasEarlySettlement) {
      final waiverPayments = payments
          .where(
            (p) =>
                (p.receiptNumber == 'INTEREST_WAIVER' ||
                    p.paymentMethod == 'waiver') &&
                p.amountPiasters > 0,
          )
          .toList();
      DateTime? earliestCashPaidAt;
      for (final p in cashOnlyPayments) {
        if (earliestCashPaidAt == null ||
            p.paidAt.isBefore(earliestCashPaidAt)) {
          earliestCashPaidAt = p.paidAt;
        }
      }
      final tailWaiverTotal = waiverPayments
          .where((w) => (w.notes ?? '').contains('[WAIVER_FROM_LAST]'))
          .fold<int>(0, (sum, w) => sum + w.amountPiasters);
      final regularWaivers = waiverPayments
          .where((w) => !(w.notes ?? '').contains('[WAIVER_FROM_LAST]'))
          .toList();
      final midContractWaiverTotal = earliestCashPaidAt == null
          ? 0
          : regularWaivers
                .where((w) => w.paidAt.isAfter(earliestCashPaidAt!))
                .fold<int>(0, (sum, w) => sum + w.amountPiasters);

      // Pre-cash regular waivers reduce the entire schedule uniformly;
      // mid-contract regular waivers split equally across unpaid entries;
      // [WAIVER_FROM_LAST] waivers always deduct from the last unpaid entry backwards.
      final preMidContractObligation =
          contract.remainingPiasters +
          paidTowardsScheduleCash +
          midContractWaiverTotal +
          tailWaiverTotal;
      final exactTotalInterest =
          (preMidContractObligation - contract.principalPiasters).clamp(
            0,
            preMidContractObligation,
          );
      final effectiveTotalForSchedule =
          preMidContractObligation < contract.principalPiasters
          ? contract.downPaymentPiasters + preMidContractObligation
          : contract.totalPiasters;
      final scheduleRes = calculateSchedule(
        principalPiasters: effectiveTotalForSchedule,
        durationMonths: contract.durationMonths,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: exactTotalInterest,
        downPaymentPiasters: contract.downPaymentPiasters,
        startDate: contract.startDate,
        intervalDays: contract.intervalDays,
        firstDueDate: contract.firstDueDate,
      );
      var schedule = applyDeferralsToSchedule(
        scheduleRes.getOrElse(() => []),
        contract.deferrals,
        intervalDays: contract.intervalDays,
      );
      var allocations = allocatePaymentsToSchedule(
        schedule: schedule,
        payments: cashOnlyPayments,
      );

      if (midContractWaiverTotal > 0 && schedule.isNotEmpty) {
        final unpaidIndices = <int>[
          for (var j = 0; j < schedule.length; j++)
            if (allocations[j].remainingPiasters > 0) j,
        ];
        final cap = <int, int>{
          for (final j in unpaidIndices) j: allocations[j].remainingPiasters,
        };
        final deducted = <int, int>{for (final j in unpaidIndices) j: 0};
        var leftWaiver = midContractWaiverTotal;

        while (leftWaiver > 0) {
          final active = unpaidIndices
              .where((j) => (cap[j]! - deducted[j]!) > 0)
              .toList();
          if (active.isEmpty) break;

          final share = leftWaiver ~/ active.length;
          final rem = leftWaiver % active.length;
          if (share == 0) {
            // Put remaining odd piasters into the last open installment(s)
            for (var k = active.length - 1; k >= 0 && leftWaiver > 0; k--) {
              final j = active[k];
              final avail = cap[j]! - deducted[j]!;
              final take = leftWaiver < avail ? leftWaiver : avail;
              deducted[j] = deducted[j]! + take;
              leftWaiver -= take;
            }
            break;
          }

          for (var idx = 0; idx < active.length && leftWaiver > 0; idx++) {
            final j = active[idx];
            final isLast = idx == active.length - 1;
            final want = share + (isLast ? rem : 0);
            final avail = cap[j]! - deducted[j]!;
            final take = want < avail ? want : avail;
            deducted[j] = deducted[j]! + take;
            leftWaiver -= take;
          }
        }

        final updatedSchedule = List<InstallmentScheduleEntry>.from(schedule);
        for (final entry in deducted.entries) {
          final j = entry.key;
          final deduct = entry.value;
          if (deduct <= 0) continue;
          final old = updatedSchedule[j];
          final newAmount = old.amountPiasters - deduct;
          final newInterest = old.interestComponentPiasters >= deduct
              ? old.interestComponentPiasters - deduct
              : 0;
          final principalCut =
              deduct - (old.interestComponentPiasters - newInterest);
          final newPrincipal =
              (old.principalComponentPiasters - principalCut).clamp(0, newAmount);
          updatedSchedule[j] = InstallmentScheduleEntry(
            installmentNumber: old.installmentNumber,
            dueDate: old.dueDate,
            amountPiasters: newAmount,
            principalComponentPiasters: newPrincipal,
            interestComponentPiasters: newInterest,
            isDeferred: old.isDeferred,
            deferralReason: old.deferralReason,
          );
        }
        schedule = updatedSchedule;
        allocations = allocatePaymentsToSchedule(
          schedule: schedule,
          payments: cashOnlyPayments,
        );
      }

      if (tailWaiverTotal > 0 && schedule.isNotEmpty) {
        var leftTail = tailWaiverTotal;
        final updatedSchedule = List<InstallmentScheduleEntry>.from(schedule);
        for (var j = updatedSchedule.length - 1;
            j >= 0 && leftTail > 0;
            j--) {
          final unpaid = allocations[j].remainingPiasters;
          if (unpaid <= 0) continue;
          final deduct = leftTail < unpaid ? leftTail : unpaid;
          final old = updatedSchedule[j];
          final newAmount = old.amountPiasters - deduct;
          final newInterest = old.interestComponentPiasters >= deduct
              ? old.interestComponentPiasters - deduct
              : 0;
          final principalCut =
              deduct - (old.interestComponentPiasters - newInterest);
          final newPrincipal =
              (old.principalComponentPiasters - principalCut).clamp(0, newAmount);
          updatedSchedule[j] = InstallmentScheduleEntry(
            installmentNumber: old.installmentNumber,
            dueDate: old.dueDate,
            amountPiasters: newAmount,
            principalComponentPiasters: newPrincipal,
            interestComponentPiasters: newInterest,
            isDeferred: old.isDeferred,
            deferralReason: old.deferralReason,
          );
          leftTail -= deduct;
        }
        schedule = updatedSchedule;
        allocations = allocatePaymentsToSchedule(
          schedule: schedule,
          payments: cashOnlyPayments,
        );
      }

      final netInterest =
          (exactTotalInterest - midContractWaiverTotal - tailWaiverTotal)
              .clamp(0, exactTotalInterest);
      return (
        schedule: schedule,
        allocations: allocations,
        totalContractInterestPiasters: netInterest,
        paidTowardsScheduleCashPiasters: paidTowardsScheduleCash,
      );
    }

    final totalScheduledObligation =
        contract.remainingPiasters + nonDownPaymentsTotal;
    final exactTotalInterest =
        (totalScheduledObligation - contract.principalPiasters).clamp(
          0,
          totalScheduledObligation,
        );

    if (resched == null) {
      final scheduleRes = calculateSchedule(
        principalPiasters: contract.totalPiasters,
        durationMonths: contract.durationMonths,
        interestModel: InstallmentInterestModel.fixed,
        interestValue: exactTotalInterest,
        downPaymentPiasters: contract.downPaymentPiasters,
        startDate: contract.startDate,
        intervalDays: contract.intervalDays,
        firstDueDate: contract.firstDueDate,
      );
      final schedule = applyDeferralsToSchedule(
        scheduleRes.getOrElse(() => []),
        contract.deferrals,
        intervalDays: contract.intervalDays,
      );
      final allocations = allocatePaymentsToSchedule(
        schedule: schedule,
        payments: payments,
      );
      return (
        schedule: schedule,
        allocations: allocations,
        totalContractInterestPiasters: exactTotalInterest,
        paidTowardsScheduleCashPiasters: paidTowardsScheduleCash,
      );
    }

    // 1. Preserved paid installments from before the reschedule
    final oldEntries = <InstallmentScheduleEntry>[];
    final oldAllocations = <InstallmentScheduleAllocation>[];
    for (var i = 0; i < resched.preservedPaidEntries.length; i++) {
      final p = resched.preservedPaidEntries[i];
      final entry = InstallmentScheduleEntry(
        installmentNumber: i + 1,
        dueDate: p.dueDate,
        amountPiasters: p.paidPiasters,
        principalComponentPiasters: p.paidPiasters,
        interestComponentPiasters: 0,
      );
      oldEntries.add(entry);
      oldAllocations.add(
        InstallmentScheduleAllocation(
          entry: entry,
          paidRegularPiasters: p.paidPiasters,
          paidFromExcessPiasters: 0,
          paidAt: p.paidAt,
        ),
      );
    }

    // 2. New rescheduled installments
    final newEntriesRes = calculateRescheduledSchedule(
      remainingPiasters: resched.previousRemainingPiasters,
      extensionFeePiasters: resched.extensionFeePiasters,
      installmentsCount: resched.newInstallmentsCount,
      firstDueDate: resched.newFirstDueDate,
      intervalDays: resched.newIntervalDays,
      startInstallmentNumber: oldEntries.length + 1,
    );
    final newEntries = newEntriesRes.getOrElse(() => []);

    final combinedSchedule = applyDeferralsToSchedule(
      [...oldEntries, ...newEntries],
      contract.deferrals,
      intervalDays: resched.newIntervalDays,
    );
    final updatedNewEntries = combinedSchedule.sublist(oldEntries.length);

    final postReschedulePayments = payments
        .where(
          (p) =>
              !p.paidAt.isBefore(resched.rescheduledAt) &&
              p.receiptNumber != 'DOWN_PAYMENT',
        )
        .toList();
    final newAllocations = allocatePaymentsToSchedule(
      schedule: updatedNewEntries,
      payments: postReschedulePayments,
    );

    return (
      schedule: [...oldEntries, ...updatedNewEntries],
      allocations: [...oldAllocations, ...newAllocations],
      totalContractInterestPiasters: exactTotalInterest,
      paidTowardsScheduleCashPiasters: paidTowardsScheduleCash,
    );
  }

  /// Applies [deferrals] sequentially onto [baseSchedule]:
  /// - [InstallmentDeferralMode.shiftRemaining]: shifts target installment and all
  ///   subsequent installments forward by 1 period ([intervalDays] or 1 month).
  /// - [InstallmentDeferralMode.moveToEnd]: moves only target installment to 1 period
  ///   after the current latest due date, then sorts chronologically and renumbers.
  static List<InstallmentScheduleEntry> applyDeferralsToSchedule(
    List<InstallmentScheduleEntry> baseSchedule,
    List<InstallmentDeferralRecord> deferrals, {
    int intervalDays = 0,
  }) {
    if (baseSchedule.isEmpty || deferrals.isEmpty) return baseSchedule;
    var current = List<InstallmentScheduleEntry>.from(baseSchedule);

    for (final d in deferrals) {
      final targetIdx = current.indexWhere(
        (e) => e.installmentNumber == d.installmentNumber,
      );
      if (targetIdx == -1) continue;

      if (d.mode == InstallmentDeferralMode.shiftRemaining) {
        for (var i = targetIdx; i < current.length; i++) {
          final entry = current[i];
          current[i] = entry.copyWith(
            dueDate: addInstallmentInterval(
              entry.dueDate,
              1,
              intervalDays: intervalDays,
            ),
            isDeferred: i == targetIdx ? true : entry.isDeferred,
            deferralReason: i == targetIdx ? d.reason : entry.deferralReason,
          );
        }
      } else if (d.mode == InstallmentDeferralMode.moveToEnd) {
        var maxDue = current.first.dueDate;
        for (final e in current) {
          if (e.dueDate.isAfter(maxDue)) maxDue = e.dueDate;
        }
        final target = current[targetIdx];
        current[targetIdx] = target.copyWith(
          dueDate: addInstallmentInterval(
            maxDue,
            1,
            intervalDays: intervalDays,
          ),
          isDeferred: true,
          deferralReason: d.reason,
        );
        current.sort((a, b) => a.dueDate.compareTo(b.dueDate));
        current = [
          for (var i = 0; i < current.length; i++)
            current[i].copyWith(installmentNumber: i + 1),
        ];
      } else if (d.mode == InstallmentDeferralMode.customDate) {
        final target = current[targetIdx];
        current[targetIdx] = target.copyWith(
          dueDate: d.newDueDate,
          isDeferred: true,
          deferralReason: d.reason,
        );
        current.sort((a, b) => a.dueDate.compareTo(b.dueDate));
        current = [
          for (var i = 0; i < current.length; i++)
            current[i].copyWith(installmentNumber: i + 1),
        ];
      } else if (d.mode == InstallmentDeferralMode.mergeRemainderIntoLast ||
          d.mode == InstallmentDeferralMode.mergeRemainderIntoNext) {
        final target = current[targetIdx];
        final paidPart = (d.paidBeforeDeferralPiasters ?? 0).clamp(
          0,
          target.amountPiasters,
        );
        final remainderPart = target.amountPiasters - paidPart;
        current[targetIdx] = target.copyWith(
          amountPiasters: paidPart,
          principalComponentPiasters: paidPart,
          interestComponentPiasters: 0,
        );
        if (remainderPart > 0) {
          final destIdx =
              d.mode == InstallmentDeferralMode.mergeRemainderIntoNext
                  ? targetIdx + 1
                  : current.length - 1;
          if (destIdx > targetIdx && destIdx < current.length) {
            final dest = current[destIdx];
            current[destIdx] = dest.copyWith(
              amountPiasters: dest.amountPiasters + remainderPart,
              principalComponentPiasters:
                  dest.principalComponentPiasters + remainderPart,
              isDeferred: true,
              deferralReason: d.reason,
            );
          } else {
            current.add(
              InstallmentScheduleEntry(
                installmentNumber: current.length + 1,
                dueDate: addInstallmentInterval(
                  target.dueDate,
                  1,
                  intervalDays: intervalDays,
                ),
                amountPiasters: remainderPart,
                principalComponentPiasters: remainderPart,
                interestComponentPiasters: 0,
                isDeferred: true,
                deferralReason: d.reason,
              ),
            );
          }
        }
      } else {
        // carryRemainderToEnd: lock target at paid amount, add remainder as new installment at end
        final target = current[targetIdx];
        final paidPart = (d.paidBeforeDeferralPiasters ?? 0).clamp(
          0,
          target.amountPiasters,
        );
        final remainderPart = target.amountPiasters - paidPart;
        var maxDue = current.first.dueDate;
        for (final e in current) {
          if (e.dueDate.isAfter(maxDue)) maxDue = e.dueDate;
        }
        current[targetIdx] = target.copyWith(
          amountPiasters: paidPart,
          principalComponentPiasters: paidPart,
          interestComponentPiasters: 0,
        );
        if (remainderPart > 0) {
          current.add(
            InstallmentScheduleEntry(
              installmentNumber: current.length + 1,
              dueDate: addInstallmentInterval(
                maxDue,
                1,
                intervalDays: intervalDays,
              ),
              amountPiasters: remainderPart,
              principalComponentPiasters: remainderPart,
              interestComponentPiasters: 0,
              isDeferred: true,
              deferralReason: d.reason,
            ),
          );
        }
      }
    }

    return current;
  }
}
