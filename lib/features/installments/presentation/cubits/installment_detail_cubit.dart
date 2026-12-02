import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../customers/domain/entities/customer_entity.dart';
import '../../../customers/domain/repositories/customer_repository.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/entities/installment_payment_entity.dart';
import '../../domain/entities/installment_schedule_entry.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/customer_credit_score.dart';
import '../../domain/services/installment_calculator.dart';

enum InstallmentDetailStatus { initial, loading, success, error }

class InstallmentDetailState extends Equatable {
  final InstallmentDetailStatus status;
  final CustomerInstallmentEntity? contract;
  final String? customerName;
  final String? customerPhone;
  final CustomerCreditAssessment? creditAssessment;
  final List<InstallmentScheduleEntry> schedule;
  final List<InstallmentScheduleAllocation> allocations;
  final List<InstallmentPaymentEntity> payments;
  final int totalContractInterestPiasters;
  final int paidTowardsScheduleCashPiasters;
  final bool isCancelling;
  final bool isSettling;
  final bool isRescheduling;
  final String? errorMessage;

  const InstallmentDetailState({
    this.status = InstallmentDetailStatus.initial,
    this.contract,
    this.customerName,
    this.customerPhone,
    this.creditAssessment,
    this.schedule = const [],
    this.allocations = const [],
    this.payments = const [],
    this.totalContractInterestPiasters = 0,
    this.paidTowardsScheduleCashPiasters = 0,
    this.isCancelling = false,
    this.isSettling = false,
    this.isRescheduling = false,
    this.errorMessage,
  });

  InstallmentDetailState copyWith({
    InstallmentDetailStatus? status,
    CustomerInstallmentEntity? contract,
    String? customerName,
    String? customerPhone,
    bool clearCustomerPhone = false,
    CustomerCreditAssessment? creditAssessment,
    List<InstallmentScheduleEntry>? schedule,
    List<InstallmentScheduleAllocation>? allocations,
    List<InstallmentPaymentEntity>? payments,
    int? totalContractInterestPiasters,
    int? paidTowardsScheduleCashPiasters,
    bool? isCancelling,
    bool? isSettling,
    bool? isRescheduling,
    String? errorMessage,
  }) {
    return InstallmentDetailState(
      status: status ?? this.status,
      contract: contract ?? this.contract,
      customerName: customerName ?? this.customerName,
      customerPhone:
          clearCustomerPhone ? null : (customerPhone ?? this.customerPhone),
      creditAssessment: creditAssessment ?? this.creditAssessment,
      schedule: schedule ?? this.schedule,
      allocations: allocations ?? this.allocations,
      payments: payments ?? this.payments,
      totalContractInterestPiasters:
          totalContractInterestPiasters ?? this.totalContractInterestPiasters,
      paidTowardsScheduleCashPiasters:
          paidTowardsScheduleCashPiasters ?? this.paidTowardsScheduleCashPiasters,
      isCancelling: isCancelling ?? this.isCancelling,
      isSettling: isSettling ?? this.isSettling,
      isRescheduling: isRescheduling ?? this.isRescheduling,
      errorMessage: errorMessage,
    );
  }

  @override
  List<Object?> get props => [
        status,
        contract,
        customerName,
        customerPhone,
        creditAssessment,
        schedule,
        allocations,
        payments,
        totalContractInterestPiasters,
        paidTowardsScheduleCashPiasters,
        isCancelling,
        isSettling,
        isRescheduling,
        errorMessage,
      ];
}

class InstallmentDetailCubit extends Cubit<InstallmentDetailState> {
  final String contractId;
  final InstallmentsFacade _facade;
  final CustomerRepository _customerRepo;

  InstallmentDetailCubit({
    required this.contractId,
    required InstallmentsFacade facade,
    required CustomerRepository customerRepo,
  })  : _facade = facade,
        _customerRepo = customerRepo,
        super(const InstallmentDetailState()) {
    load();
  }

  Future<void> load({bool silent = false}) async {
    if (!silent && state.contract == null) {
      emit(state.copyWith(status: InstallmentDetailStatus.loading));
    }

    final contractRes = await _facade.getContract(contractId);
    if (contractRes.isLeft()) {
      emit(state.copyWith(
        status: InstallmentDetailStatus.error,
        errorMessage: contractRes.fold((f) => f.message, (_) => ''),
      ));
      return;
    }

    final contract = contractRes.getOrElse(() => throw Exception());

    // Fetch customer name & primary phone
    String? customerName;
    String? customerPhone;
    final customerRes = await _customerRepo.getCustomerById(contract.customerId);
    customerRes.fold(
      (_) => null,
      (cust) {
        customerName = cust?.name;
        if (cust != null && CustomerEntity.isRealPhoneValue(cust.phone)) {
          customerPhone = cust.phone.trim();
        }
      },
    );

    // Fetch payments
    final paymentsRes = await _facade.listPayments(contractId);
    final payments = paymentsRes.getOrElse(() => []);

    final creditRes = await _facade.getCustomerCreditAssessment(contract.customerId);
    final creditAssessment = creditRes.fold((_) => null, (a) => a);

    final built = InstallmentCalculator.buildScheduleWithReschedule(
      contract: contract,
      payments: payments,
    );

    emit(state.copyWith(
      status: InstallmentDetailStatus.success,
      contract: contract,
      customerName: customerName,
      customerPhone: customerPhone,
      clearCustomerPhone: customerPhone == null,
      creditAssessment: creditAssessment,
      schedule: built.schedule,
      allocations: built.allocations,
      payments: payments,
      totalContractInterestPiasters: built.totalContractInterestPiasters,
      paidTowardsScheduleCashPiasters: built.paidTowardsScheduleCashPiasters,
    ));
  }

  Future<void> refresh() => load(silent: true);

  Future<bool> rescheduleContract({
    required int newInstallmentsCount,
    required int newIntervalDays,
    required DateTime newFirstDueDate,
    int extensionFeePiasters = 0,
    String? notes,
    required String pin,
  }) async {
    emit(state.copyWith(isRescheduling: true, errorMessage: null));
    final res = await _facade.rescheduleContract(
      contractId: contractId,
      newInstallmentsCount: newInstallmentsCount,
      newIntervalDays: newIntervalDays,
      newFirstDueDate: newFirstDueDate,
      extensionFeePiasters: extensionFeePiasters,
      notes: notes,
      pin: pin,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(isRescheduling: false, errorMessage: failure.message));
        return false;
      },
      (_) async {
        emit(state.copyWith(isRescheduling: false));
        await load(silent: true);
        return true;
      },
    );
  }

  Future<bool> deferInstallment({
    required int installmentNumber,
    required InstallmentDeferralMode mode,
    required String reason,
    required String pin,
    DateTime? customDueDate,
  }) async {
    emit(state.copyWith(isRescheduling: true, errorMessage: null));
    final res = await _facade.deferInstallment(
      contractId: contractId,
      installmentNumber: installmentNumber,
      mode: mode,
      reason: reason,
      pin: pin,
      customDueDate: customDueDate,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(isRescheduling: false, errorMessage: failure.message));
        return false;
      },
      (_) async {
        emit(state.copyWith(isRescheduling: false));
        await load(silent: true);
        return true;
      },
    );
  }

  Future<bool> updateCustomerPrimaryContact({
    required String name,
    required String phone,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      emit(state.copyWith(errorMessage: 'اسم العميل لا يمكن أن يكون فارغاً'));
      return false;
    }
    final contract = state.contract;
    if (contract == null) {
      emit(state.copyWith(errorMessage: 'لم يتم تحميل بيانات العقد'));
      return false;
    }
    final customerRes = await _customerRepo.getCustomerById(contract.customerId);
    return customerRes.fold(
      (failure) {
        emit(state.copyWith(errorMessage: failure.message));
        return false;
      },
      (cust) async {
        if (cust == null) {
          emit(state.copyWith(errorMessage: 'تعذر العثور على ملف العميل'));
          return false;
        }
        final trimmedPhone = phone.trim();
        final nextPhone = trimmedPhone.isNotEmpty
            ? trimmedPhone
            : (cust.hasRealPhone
                ? '${CustomerEntity.noPhonePrefix}${cust.id}'
                : cust.phone);
        final updateRes = await _customerRepo.updateCustomer(
          cust.copyWith(name: trimmedName, phone: nextPhone),
        );
        return updateRes.fold(
          (failure) {
            emit(state.copyWith(errorMessage: failure.message));
            return false;
          },
          (_) => true,
        );
      },
    );
  }

  Future<bool> updateContractContactInfo({
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
    String? productDescription,
    String? contractNotes,
  }) async {
    final res = await _facade.updateContractContactInfo(
      contractId: contractId,
      secondaryPhone: secondaryPhone,
      guarantorName: guarantorName,
      guarantorPhone: guarantorPhone,
      productDescription: productDescription,
      contractNotes: contractNotes,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(errorMessage: failure.message));
        return false;
      },
      (_) async {
        await load(silent: true);
        return true;
      },
    );
  }

  Future<List<({String name, String phone})>> getSavedGuarantors({
    String? customerId,
  }) =>
      _facade.getSavedGuarantors(customerId: customerId);

  Future<bool> applyWaiverDiscount({
    required int waiverPiasters,
    required String reason,
    required String pin,
  }) async {
    emit(state.copyWith(isRescheduling: true, errorMessage: null));
    final res = await _facade.applyWaiverDiscount(
      contractId: contractId,
      waiverPiasters: waiverPiasters,
      reason: reason,
      pin: pin,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(isRescheduling: false, errorMessage: failure.message));
        return false;
      },
      (_) async {
        emit(state.copyWith(isRescheduling: false));
        await load(silent: true);
        return true;
      },
    );
  }

  Future<bool> settleEarly({
    required int waivedInterestPiasters,
    required String paymentMethod,
    required String pin,
    String? notes,
    DateTime? settledAt,
  }) async {
    emit(state.copyWith(isSettling: true, errorMessage: null));
    final res = await _facade.settleContractEarly(
      contractId: contractId,
      waivedInterestPiasters: waivedInterestPiasters,
      paymentMethod: paymentMethod,
      pin: pin,
      notes: notes,
      settledAt: settledAt,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(isSettling: false, errorMessage: failure.message));
        return false;
      },
      (_) {
        emit(state.copyWith(isSettling: false));
        load();
        return true;
      },
    );
  }

  Future<bool> cancelContract(String pin, {String? reason}) async {
    emit(state.copyWith(isCancelling: true));
    final res = await _facade.cancelContract(
      contractId: contractId,
      pin: pin,
      reason: reason,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(isCancelling: false, errorMessage: failure.message));
        return false;
      },
      (_) {
        emit(state.copyWith(isCancelling: false));
        load();
        return true;
      },
    );
  }

  Future<bool> updateLegalStatus(bool isLegalCase) async {
    final res = await _facade.updateLegalStatus(
      contractId: contractId,
      isLegalCase: isLegalCase,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(errorMessage: failure.message));
        return false;
      },
      (_) {
        load();
        return true;
      },
    );
  }

  Future<bool> writeOffBadDebt({
    required String reason,
    required String pin,
  }) async {
    final res = await _facade.writeOffBadDebt(
      contractId: contractId,
      reason: reason,
      pin: pin,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(errorMessage: failure.message));
        return false;
      },
      (_) {
        load();
        return true;
      },
    );
  }

  Future<bool> markPromissoryNoteDelivered(bool delivered, {bool hasNote = true}) async {
    final res = await _facade.markPromissoryNoteDelivered(
      contractId: contractId,
      delivered: delivered,
      deliveredAt: delivered ? DateTime.now() : null,
      hasNote: hasNote,
    );
    return res.fold(
      (failure) {
        emit(state.copyWith(errorMessage: failure.message));
        return false;
      },
      (_) {
        load();
        return true;
      },
    );
  }
}

