import 'package:equatable/equatable.dart';

import '../../../../core/utils/money.dart';
import '../entities/customer_installment_entity.dart';
import '../entities/installment_payment_entity.dart';
import 'installment_calculator.dart';

enum CustomerCreditTier {
  newCustomer,
  reliable,
  occasionalDelay,
  highRisk,
}

class CustomerCreditAssessment extends Equatable {
  final CustomerCreditTier tier;
  final String badgeLabel;
  final String reasonSummary;
  final int maxOverdueDays;
  final int currentOverdueAmountPiasters;

  const CustomerCreditAssessment({
    required this.tier,
    required this.badgeLabel,
    required this.reasonSummary,
    this.maxOverdueDays = 0,
    this.currentOverdueAmountPiasters = 0,
  });

  @override
  List<Object?> get props => [
        tier,
        badgeLabel,
        reasonSummary,
        maxOverdueDays,
        currentOverdueAmountPiasters,
      ];
}

class CustomerCreditScore {
  const CustomerCreditScore._();

  static CustomerCreditAssessment evaluate({
    required List<CustomerInstallmentEntity> contracts,
    required Map<String, List<InstallmentPaymentEntity>> paymentsByContract,
    DateTime? now,
  }) {
    if (contracts.isEmpty) {
      return const CustomerCreditAssessment(
        tier: CustomerCreditTier.newCustomer,
        badgeLabel: 'عميل جديد',
        reasonSummary: 'أول تعامل تقسيط لهذا العميل',
      );
    }

    final refNow = now ?? DateTime.now();
    final today = DateTime(refNow.year, refNow.month, refNow.day);

    var hasBadStatus = false;
    var maxCurrentOverdueDays = 0;
    var currentOverdueAmountPiasters = 0;
    var maxHistoricalDelayDays = 0;
    var historicalLateCount = 0;

    for (final c in contracts) {
      if (c.status == 'legal_case' ||
          c.status == 'written_off' ||
          c.status == 'cancelled_bad_debt') {
        hasBadStatus = true;
      }

      final payments = paymentsByContract[c.id] ?? const <InstallmentPaymentEntity>[];
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: c,
        payments: payments,
      );
      final allocations = InstallmentCalculator.allocatePaymentsToSchedule(
        schedule: built.schedule,
        payments: payments,
      );

      final isActiveContract = c.status != 'cancelled' &&
          c.status != 'completed' &&
          c.status != 'written_off' &&
          c.status != 'cancelled_bad_debt' &&
          c.remainingPiasters > 0;

      for (final alloc in allocations) {
        final delay = alloc.daysFromDueDate;
        if (delay != null && delay > 3) {
          historicalLateCount++;
          if (delay > maxHistoricalDelayDays) {
            maxHistoricalDelayDays = delay;
          }
        }

        if (isActiveContract && !alloc.isPaid) {
          final dueDay = DateTime(
            alloc.entry.dueDate.year,
            alloc.entry.dueDate.month,
            alloc.entry.dueDate.day,
          );
          final diff = today.difference(dueDay).inDays;
          if (diff > 0) {
            currentOverdueAmountPiasters += alloc.remainingPiasters;
            if (diff > maxCurrentOverdueDays) {
              maxCurrentOverdueDays = diff;
            }
          }
        }
      }
    }

    if (hasBadStatus || maxCurrentOverdueDays >= 15) {
      final reason = maxCurrentOverdueDays >= 15
          ? 'متأخر منذ $maxCurrentOverdueDays يوم — متبقي حالي ${Money(currentOverdueAmountPiasters).toDisplay()} ج.م'
          : 'عقد محوّل لإجراء قانوني / دين معدوم';
      return CustomerCreditAssessment(
        tier: CustomerCreditTier.highRisk,
        badgeLabel: 'تنبيه تعثر',
        reasonSummary: reason,
        maxOverdueDays: maxCurrentOverdueDays,
        currentOverdueAmountPiasters: currentOverdueAmountPiasters,
      );
    }

    if (maxCurrentOverdueDays > 0 || historicalLateCount > 0) {
      final maxDays = maxCurrentOverdueDays > 0
          ? maxCurrentOverdueDays
          : maxHistoricalDelayDays;
      final reason = maxCurrentOverdueDays > 0
          ? 'متأخر حالياً منذ $maxCurrentOverdueDays يوم — متبقي حالي ${Money(currentOverdueAmountPiasters).toDisplay()} ج.م'
          : 'تأخير سابق حتى $maxHistoricalDelayDays يوم في السداد';
      return CustomerCreditAssessment(
        tier: CustomerCreditTier.occasionalDelay,
        badgeLabel: 'يتأخر أحياناً',
        reasonSummary: reason,
        maxOverdueDays: maxDays,
        currentOverdueAmountPiasters: currentOverdueAmountPiasters,
      );
    }

    return const CustomerCreditAssessment(
      tier: CustomerCreditTier.reliable,
      badgeLabel: 'عميل ملتزم',
      reasonSummary: 'منتظم في السداد بدون متأخرات حالية',
    );
  }
}

