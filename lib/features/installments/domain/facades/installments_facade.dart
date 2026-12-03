import 'package:dartz/dartz.dart';

import '../../../../core/errors/failures.dart';
import '../../../pos/domain/entities/payment_split.dart';
import '../../data/services/installment_automation_settings_service.dart';
import '../entities/customer_installment_entity.dart';
import '../entities/customer_installments_summary.dart';
import '../entities/bulk_installment_payment_result.dart';
import '../entities/early_settlement_outcome.dart';
import '../entities/installment_payment_entity.dart';
import '../entities/installment_plan_entity.dart';
import '../entities/installment_schedule_entry.dart';
import '../entities/installment_summary.dart';
import '../services/customer_credit_score.dart';
import '../services/installment_calculator.dart';

abstract class InstallmentsFacade {
  // Plans
  Future<Either<Failure, InstallmentPlanEntity>> createPlan({
    required String name,
    String? description,
    required int durationMonths,
    int intervalDays = 0,
    required int downPaymentPiasters,
    required int interestBp,
  });
  Future<Either<Failure, List<InstallmentPlanEntity>>> listPlans();
  Future<Either<Failure, Unit>> updatePlan(InstallmentPlanEntity plan);
  Future<Either<Failure, Unit>> deactivatePlan(String planId);

  // Contracts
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
  });
  Future<Either<Failure, CustomerInstallmentEntity>> getContract(String id);
  Future<Either<Failure, List<CustomerInstallmentEntity>>> listContracts({
    String? customerId,
    String? status,
    DateTime? fromDate,
    DateTime? toDate,
  });
  Future<Either<Failure, List<CustomerInstallmentsSummary>>>
  getGroupedByCustomer({required DateTime now, bool includeInactive = false});
  Future<Either<Failure, List<CustomerInstallmentEntity>>>
  listOverdueContracts();
  Future<Either<Failure, Unit>> cancelContract({
    required String contractId,
    required String pin,
    String? reason,
  });
  Future<Either<Failure, Unit>> updateLegalStatus({
    required String contractId,
    required bool isLegalCase,
  });
  Future<Either<Failure, Unit>> writeOffBadDebt({
    required String contractId,
    required String reason,
    required String pin,
  });
  Future<Either<Failure, Unit>> markPromissoryNoteDelivered({
    required String contractId,
    required bool delivered,
    DateTime? deliveredAt,
    bool hasNote = true,
  });
  Future<Either<Failure, CustomerInstallmentEntity>> rescheduleContract({
    required String contractId,
    required int newInstallmentsCount,
    required int newIntervalDays,
    required DateTime newFirstDueDate,
    int extensionFeePiasters = 0,
    String? notes,
    required String pin,
  });
  Future<Either<Failure, CustomerInstallmentEntity>> deferInstallment({
    required String contractId,
    required int installmentNumber,
    required InstallmentDeferralMode mode,
    required String reason,
    required String pin,
    DateTime? customDueDate,
  });

  /// Applies underpayment auto-merge policy across all open active contracts
  /// and returns the number of installments closed/merged.
  Future<int> applyAutomationPolicyToExistingContracts(
    InstallmentAutomationSettings settings,
  );
  Future<Either<Failure, Unit>> updateContractContactInfo({
    required String contractId,
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
    String? productDescription,
    String? contractNotes,
  });

  /// Returns distinct saved guarantors from existing contracts, prioritizing
  /// guarantors previously associated with [customerId] if provided.
  Future<List<({String name, String phone})>> getSavedGuarantors({
    String? customerId,
  });

  /// Applies a non-cash waiver/rounding discount onto an active contract's
  /// remaining balance (recorded as INTEREST_WAIVER without touching cash drawer).
  Future<Either<Failure, CustomerInstallmentEntity>> applyWaiverDiscount({
    required String contractId,
    required int waiverPiasters,
    required String reason,
    required String pin,
  });

  // Payments
  Future<Either<Failure, InstallmentPaymentEntity>> recordPayment({
    required String contractId,
    required int amountPiasters,
    required String paymentMethod, // 'cash' | 'card'
    String? receiptNumber,
    String? notes,
    required String pin,
    DateTime? paidAt,
    String? operationId,
  });
  Future<Either<Failure, BulkInstallmentPaymentResult>>
  recordBulkCustomerPayment({
    required String customerId,
    required int amountPiasters,
    required String paymentMethod, // 'cash' | 'card'
    String? receiptNumber,
    String? notes,
    required String pin,
  });
  Future<Either<Failure, EarlySettlementOutcome>> settleContractEarly({
    required String contractId,
    required int waivedInterestPiasters,
    required String paymentMethod, // 'cash' | 'card'
    String? notes,
    required String pin,
    DateTime? settledAt,
  });
  Future<Either<Failure, List<InstallmentPaymentEntity>>> listPayments(
    String contractId,
  );
  Future<Either<Failure, Map<String, List<InstallmentPaymentEntity>>>>
      listPaymentsForContracts(List<String> contractIds);

  // Summary (2C-2B)
  Future<Either<Failure, InstallmentSummary>> getSummary({DateTime? now});
  Future<Either<Failure, CustomerCreditAssessment>> getCustomerCreditAssessment(
    String customerId, {
    DateTime? now,
  });

  // Calculation (2B)
  Either<Failure, List<InstallmentScheduleEntry>> calculateSchedule({
    required int principalPiasters,
    required int durationMonths,
    required InstallmentInterestModel interestModel,
    required int interestValue,
    required int downPaymentPiasters,
    required DateTime startDate,
    int intervalDays = 0,
  });
}

/// Optional capability for facades that track non-fatal metadata corruption
/// warnings (e.g. malformed `app_meta` JSON) so the UI can alert the manager
/// without crashing the contracts screen.
abstract interface class InstallmentsMetaWarningSource {
  String? get lastMetaWarning;
}
