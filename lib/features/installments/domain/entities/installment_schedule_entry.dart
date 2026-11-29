import 'package:equatable/equatable.dart';

class InstallmentScheduleEntry extends Equatable {
  final int installmentNumber;
  final DateTime dueDate;
  final int amountPiasters;
  final int principalComponentPiasters;
  final int interestComponentPiasters;
  final bool isDeferred;
  final String? deferralReason;

  const InstallmentScheduleEntry({
    required this.installmentNumber,
    required this.dueDate,
    required this.amountPiasters,
    required this.principalComponentPiasters,
    required this.interestComponentPiasters,
    this.isDeferred = false,
    this.deferralReason,
  });

  InstallmentScheduleEntry copyWith({
    int? installmentNumber,
    DateTime? dueDate,
    int? amountPiasters,
    int? principalComponentPiasters,
    int? interestComponentPiasters,
    bool? isDeferred,
    String? deferralReason,
  }) {
    return InstallmentScheduleEntry(
      installmentNumber: installmentNumber ?? this.installmentNumber,
      dueDate: dueDate ?? this.dueDate,
      amountPiasters: amountPiasters ?? this.amountPiasters,
      principalComponentPiasters:
          principalComponentPiasters ?? this.principalComponentPiasters,
      interestComponentPiasters:
          interestComponentPiasters ?? this.interestComponentPiasters,
      isDeferred: isDeferred ?? this.isDeferred,
      deferralReason: deferralReason ?? this.deferralReason,
    );
  }

  @override
  List<Object?> get props => [
        installmentNumber,
        dueDate,
        amountPiasters,
        principalComponentPiasters,
        interestComponentPiasters,
        isDeferred,
        deferralReason,
      ];
}
