import 'dart:async';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import 'package:dartz/dartz.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/utils/arabic_text_helper.dart';
import '../../../customers/domain/repositories/customer_repository.dart';
import '../../data/services/installment_automation_settings_service.dart';
import '../../domain/entities/bulk_installment_payment_result.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/entities/customer_installments_summary.dart';
import '../../domain/entities/installment_payment_entity.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/installment_calculator.dart';

class ContractNextDueInfo extends Equatable {
  final DateTime dueDate;
  final int remainingPiasters;

  const ContractNextDueInfo({
    required this.dueDate,
    required this.remainingPiasters,
  });

  @override
  List<Object?> get props => [dueDate, remainingPiasters];
}

enum InstallmentsListStatus { initial, loading, success, error }

class InstallmentsListState extends Equatable {
  final InstallmentsListStatus status;
  final List<CustomerInstallmentEntity> allContracts;
  final List<CustomerInstallmentEntity> contracts;
  final List<CustomerInstallmentsSummary> allGrouped;
  final List<CustomerInstallmentsSummary> groupedByCustomer;
  final Map<String, String> customerNames;
  final Map<String, ContractNextDueInfo> nextDueByContractId;
  final String filter; // 'all', 'active', 'completed', 'overdue', 'legal_case', 'cancelled'
  final String dateFilter; // 'all_dates', 'today', 'this_week', 'this_month', 'custom'
  final String sortBy; // 'default', 'most_overdue', 'soonest_due', 'highest_remaining'
  final DateTime? customFromDate;
  final DateTime? customToDate;
  final String searchQuery;
  final String? errorMessage;
  final String? metaWarning;

  const InstallmentsListState({
    this.status = InstallmentsListStatus.initial,
    this.allContracts = const [],
    this.contracts = const [],
    this.allGrouped = const [],
    this.groupedByCustomer = const [],
    this.customerNames = const {},
    this.nextDueByContractId = const {},
    this.filter = 'all',
    this.dateFilter = 'all_dates',
    this.sortBy = 'default',
    this.customFromDate,
    this.customToDate,
    this.searchQuery = '',
    this.errorMessage,
    this.metaWarning,
  });

  InstallmentsListState copyWith({
    InstallmentsListStatus? status,
    List<CustomerInstallmentEntity>? allContracts,
    List<CustomerInstallmentEntity>? contracts,
    List<CustomerInstallmentsSummary>? allGrouped,
    List<CustomerInstallmentsSummary>? groupedByCustomer,
    Map<String, String>? customerNames,
    Map<String, ContractNextDueInfo>? nextDueByContractId,
    String? filter,
    String? dateFilter,
    String? sortBy,
    DateTime? customFromDate,
    DateTime? customToDate,
    String? searchQuery,
    String? errorMessage,
    String? metaWarning,
  }) {
    return InstallmentsListState(
      status: status ?? this.status,
      allContracts: allContracts ?? this.allContracts,
      contracts: contracts ?? this.contracts,
      allGrouped: allGrouped ?? this.allGrouped,
      groupedByCustomer: groupedByCustomer ?? this.groupedByCustomer,
      customerNames: customerNames ?? this.customerNames,
      nextDueByContractId: nextDueByContractId ?? this.nextDueByContractId,
      filter: filter ?? this.filter,
      dateFilter: dateFilter ?? this.dateFilter,
      sortBy: sortBy ?? this.sortBy,
      customFromDate: customFromDate ?? this.customFromDate,
      customToDate: customToDate ?? this.customToDate,
      searchQuery: searchQuery ?? this.searchQuery,
      errorMessage: errorMessage,
      metaWarning: metaWarning,
    );
  }

  @override
  List<Object?> get props => [
        status,
        allContracts,
        contracts,
        allGrouped,
        groupedByCustomer,
        customerNames,
        nextDueByContractId,
        filter,
        dateFilter,
        sortBy,
        customFromDate,
        customToDate,
        searchQuery,
        errorMessage,
        metaWarning,
      ];
}

@injectable
class InstallmentsListCubit extends Cubit<InstallmentsListState> {
  final InstallmentsFacade _facade;
  final CustomerRepository _customerRepo;
  Timer? _debounceTimer;
  bool _initialSortApplied = false;

  InstallmentsListCubit(
    this._facade,
    this._customerRepo,
  ) : super(const InstallmentsListState()) {
    loadContracts();
  }

  @override
  Future<void> close() {
    _debounceTimer?.cancel();
    return super.close();
  }

  Future<void> loadContracts() async {
    emit(state.copyWith(status: InstallmentsListStatus.loading));

    var effectiveSortBy = state.sortBy;
    if (!_initialSortApplied &&
        getIt.isRegistered<InstallmentAutomationSettingsService>()) {
      try {
        final autoSettings =
            await getIt<InstallmentAutomationSettingsService>().load();
        if (!_initialSortApplied && state.sortBy == 'default') {
          effectiveSortBy = autoSettings.defaultListSort;
        }
      } catch (_) {}
    }

    final now = DateTime.now();
    final groupedRes = await _facade.getGroupedByCustomer(
      now: now,
      includeInactive: true,
    );
    final groups = groupedRes.getOrElse(() => []);

    // Fetch customers to map customerId to name
    final customersRes = await _customerRepo.getCustomers();
    final customerMap = <String, String>{};
    customersRes.fold(
      (_) => null,
      (customers) {
        for (final c in customers) {
          customerMap[c.id] = c.name;
        }
      },
    );

    final contractsRes = await _facade.listContracts();
    if (contractsRes.isLeft()) {
      contractsRes.fold(
        (failure) => emit(state.copyWith(
          status: InstallmentsListStatus.error,
          errorMessage: failure.message,
        )),
        (_) {},
      );
      return;
    }

    final contracts = contractsRes.getOrElse(() => []);
    final activeIds = contracts
        .where((c) =>
            c.remainingPiasters > 0 &&
            c.status != 'completed' &&
            c.status != 'cancelled')
        .map((c) => c.id)
        .toList();

    Map<String, List<InstallmentPaymentEntity>> paymentsMap = const {};
    if (activeIds.isNotEmpty) {
      try {
        final paymentsRes = await _facade.listPaymentsForContracts(activeIds);
        paymentsMap = paymentsRes.getOrElse(() => {});
      } catch (_) {
        paymentsMap = const {};
      }
    }

    final nextDueMap = <String, ContractNextDueInfo>{};
    for (final c in contracts) {
      if (c.remainingPiasters <= 0 ||
          c.status == 'completed' ||
          c.status == 'cancelled') {
        continue;
      }
      final payments = paymentsMap[c.id] ?? const <InstallmentPaymentEntity>[];
      final built = InstallmentCalculator.buildScheduleWithReschedule(
        contract: c,
        payments: payments,
      );
      final pendingAlloc =
          built.allocations.where((a) => !a.isPaid).toList();
      if (pendingAlloc.isNotEmpty) {
        final first = pendingAlloc.first;
        nextDueMap[c.id] = ContractNextDueInfo(
          dueDate: first.entry.dueDate,
          remainingPiasters: first.remainingPiasters,
        );
      } else if (c.nextDueDate != null) {
        nextDueMap[c.id] = ContractNextDueInfo(
          dueDate: c.nextDueDate!,
          remainingPiasters: c.monthlyAmountPiasters > 0 &&
                  c.monthlyAmountPiasters < c.remainingPiasters
              ? c.monthlyAmountPiasters
              : c.remainingPiasters,
        );
      }
    }

    final filteredContracts = _applyFilters(
      contracts,
      state.searchQuery,
      state.filter,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      customerMap,
      nextDueByContractId: nextDueMap,
      sortBy: effectiveSortBy,
    );
    final filteredGroups = _applyGroupFilters(
      groups,
      state.searchQuery,
      state.filter,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      nextDueByContractId: nextDueMap,
      sortBy: effectiveSortBy,
    );
    final metaWarning = _facade is InstallmentsMetaWarningSource
        ? (_facade as InstallmentsMetaWarningSource).lastMetaWarning
        : null;
    _initialSortApplied = true;
    emit(state.copyWith(
      status: InstallmentsListStatus.success,
      allContracts: contracts,
      contracts: filteredContracts,
      allGrouped: groups,
      groupedByCustomer: filteredGroups,
      customerNames: customerMap,
      nextDueByContractId: nextDueMap,
      sortBy: effectiveSortBy,
      metaWarning: metaWarning,
    ));
  }

  Future<void> loadGrouped() async {
    await loadContracts();
  }

  Future<Either<Failure, BulkInstallmentPaymentResult>> recordBulkCustomerPayment({
    required String customerId,
    required int amountPiasters,
    required String paymentMethod,
    required String pin,
    String? notes,
  }) async {
    final res = await _facade.recordBulkCustomerPayment(
      customerId: customerId,
      amountPiasters: amountPiasters,
      paymentMethod: paymentMethod,
      pin: pin,
      notes: notes,
    );
    if (res.isRight()) {
      await loadContracts();
    }
    return res;
  }

  void setFilter(String status) {
    final filteredContracts = _applyFilters(
      state.allContracts,
      state.searchQuery,
      status,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      state.customerNames,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: state.sortBy,
    );
    final filteredGroups = _applyGroupFilters(
      state.allGrouped,
      state.searchQuery,
      status,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: state.sortBy,
    );
    emit(state.copyWith(
      filter: status,
      contracts: filteredContracts,
      groupedByCustomer: filteredGroups,
    ));
  }

  void setDateFilter(String dateFilter, {DateTime? customFrom, DateTime? customTo}) {
    final from = customFrom ?? (dateFilter == 'all_dates' ? null : state.customFromDate);
    final to = customTo ?? (dateFilter == 'all_dates' ? null : state.customToDate);
    final filteredContracts = _applyFilters(
      state.allContracts,
      state.searchQuery,
      state.filter,
      dateFilter,
      from,
      to,
      state.customerNames,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: state.sortBy,
    );
    final filteredGroups = _applyGroupFilters(
      state.allGrouped,
      state.searchQuery,
      state.filter,
      dateFilter,
      from,
      to,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: state.sortBy,
    );
    emit(state.copyWith(
      dateFilter: dateFilter,
      customFromDate: from,
      customToDate: to,
      contracts: filteredContracts,
      groupedByCustomer: filteredGroups,
    ));
  }

  void setSortBy(String sortBy) {
    _initialSortApplied = true;
    final filteredContracts = _applyFilters(
      state.allContracts,
      state.searchQuery,
      state.filter,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      state.customerNames,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: sortBy,
    );
    final filteredGroups = _applyGroupFilters(
      state.allGrouped,
      state.searchQuery,
      state.filter,
      state.dateFilter,
      state.customFromDate,
      state.customToDate,
      nextDueByContractId: state.nextDueByContractId,
      sortBy: sortBy,
    );
    emit(state.copyWith(
      sortBy: sortBy,
      contracts: filteredContracts,
      groupedByCustomer: filteredGroups,
    ));
  }

  void setSearchQuery(String query) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      final filteredContracts = _applyFilters(
        state.allContracts,
        query,
        state.filter,
        state.dateFilter,
        state.customFromDate,
        state.customToDate,
        state.customerNames,
        nextDueByContractId: state.nextDueByContractId,
        sortBy: state.sortBy,
      );
      final filteredGroups = _applyGroupFilters(
        state.allGrouped,
        query,
        state.filter,
        state.dateFilter,
        state.customFromDate,
        state.customToDate,
        nextDueByContractId: state.nextDueByContractId,
        sortBy: state.sortBy,
      );
      emit(state.copyWith(
        searchQuery: query,
        contracts: filteredContracts,
        groupedByCustomer: filteredGroups,
      ));
    });
  }

  static bool _matchesDateFilter(
    CustomerInstallmentEntity c,
    String dateFilter,
    DateTime now, {
    Map<String, ContractNextDueInfo> nextDueByContractId = const {},
    DateTime? customFrom,
    DateTime? customTo,
  }) {
    if (dateFilter == 'all_dates') return true;
    final due = nextDueByContractId[c.id]?.dueDate ?? c.nextDueDate;
    if (due == null) return false;

    final dueDateOnly = DateTime(due.year, due.month, due.day);
    final today = DateTime(now.year, now.month, now.day);

    switch (dateFilter) {
      case 'today':
        return dueDateOnly.isAtSameMomentAs(today);

      case 'this_week':
        // Include any contract due this current calendar week or next 7 days
        final daysFromSat = (now.weekday == DateTime.saturday) ? 0 : (now.weekday % 7) + 1;
        final startOfWeek = today.subtract(Duration(days: daysFromSat));
        final endOfWeek = startOfWeek.add(const Duration(days: 6, hours: 23, minutes: 59, seconds: 59));
        final next7Days = today.add(const Duration(days: 7, hours: 23, minutes: 59, seconds: 59));
        final weekEnd = endOfWeek.isAfter(next7Days) ? endOfWeek : next7Days;
        return !due.isBefore(startOfWeek) && !due.isAfter(weekEnd);

      case 'this_month':
        final isSameMonth = due.year == now.year && due.month == now.month;
        final next30Days = today.add(const Duration(days: 30, hours: 23, minutes: 59, seconds: 59));
        return isSameMonth || (!due.isBefore(today) && !due.isAfter(next30Days));

      case 'custom':
        if (customFrom != null && customTo != null) {
          final from = DateTime(customFrom.year, customFrom.month, customFrom.day);
          final to = DateTime(customTo.year, customTo.month, customTo.day, 23, 59, 59);
          return !due.isBefore(from) && !due.isAfter(to);
        }
        return true;

      default:
        return true;
    }
  }

  static int? _contractOverdueDays(
    CustomerInstallmentEntity c,
    DateTime today, {
    Map<String, ContractNextDueInfo> nextDueByContractId = const {},
  }) {
    final nextDue = nextDueByContractId[c.id]?.dueDate ?? c.nextDueDate;
    if (c.remainingPiasters <= 0 ||
        c.status == 'completed' ||
        c.status == 'cancelled' ||
        nextDue == null) {
      return null;
    }
    final due = DateTime(nextDue.year, nextDue.month, nextDue.day);
    return today.difference(due).inDays;
  }

  static DateTime? _contractNextDue(
    CustomerInstallmentEntity c, {
    Map<String, ContractNextDueInfo> nextDueByContractId = const {},
  }) {
    if (c.remainingPiasters <= 0 ||
        c.status == 'completed' ||
        c.status == 'cancelled') {
      return null;
    }
    return nextDueByContractId[c.id]?.dueDate ?? c.nextDueDate;
  }

  static int _compareNullableDesc(int? a, int? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return b.compareTo(a);
  }

  static int _compareNullableAscDate(DateTime? a, DateTime? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  List<CustomerInstallmentEntity> _applyFilters(
    List<CustomerInstallmentEntity> list,
    String query,
    String filter,
    String dateFilter,
    DateTime? customFrom,
    DateTime? customTo,
    Map<String, String> names, {
    Map<String, ContractNextDueInfo> nextDueByContractId = const {},
    String sortBy = 'default',
  }) {
    var result = list;
    final now = DateTime.now();

    // 1. Status Filter
    if (filter != 'all') {
      result = result.where((c) {
        final computed = c.statusAt(now);
        return computed == filter;
      }).toList();
    }

    // 2. Date Filter
    if (dateFilter != 'all_dates') {
      result = result.where((c) {
        return _matchesDateFilter(
          c,
          dateFilter,
          now,
          nextDueByContractId: nextDueByContractId,
          customFrom: customFrom,
          customTo: customTo,
        );
      }).toList();
    }

    // 3. Search Query (Customer name, contract ID, secondary phone, guarantor, or item)
    final q = query.trim();
    if (q.isNotEmpty) {
      final lowerQ = q.toLowerCase();
      result = result.where((c) {
        final name = names[c.customerId] ?? '';
        return ArabicTextHelper.containsNormalized(name, q) ||
            c.id.toLowerCase().contains(lowerQ) ||
            (c.secondaryPhone?.contains(q) ?? false) ||
            (c.guarantorPhone?.contains(q) ?? false) ||
            (c.guarantorName != null &&
                ArabicTextHelper.containsNormalized(c.guarantorName!, q)) ||
            (c.productDescription != null &&
                ArabicTextHelper.containsNormalized(c.productDescription!, q));
      }).toList();
    }

    // 4. Sort
    if (sortBy != 'default') {
      final today = DateTime(now.year, now.month, now.day);
      result = List<CustomerInstallmentEntity>.from(result);
      switch (sortBy) {
        case 'most_overdue':
          result.sort(
            (a, b) => _compareNullableDesc(
              _contractOverdueDays(a, today, nextDueByContractId: nextDueByContractId),
              _contractOverdueDays(b, today, nextDueByContractId: nextDueByContractId),
            ),
          );
          break;
        case 'soonest_due':
          result.sort(
            (a, b) => _compareNullableAscDate(
              _contractNextDue(a, nextDueByContractId: nextDueByContractId),
              _contractNextDue(b, nextDueByContractId: nextDueByContractId),
            ),
          );
          break;
        case 'highest_remaining':
          result.sort((a, b) => b.remainingPiasters.compareTo(a.remainingPiasters));
          break;
      }
    }

    return result;
  }

  List<CustomerInstallmentsSummary> _applyGroupFilters(
    List<CustomerInstallmentsSummary> list,
    String query,
    String filter,
    String dateFilter,
    DateTime? customFrom,
    DateTime? customTo, {
    Map<String, ContractNextDueInfo> nextDueByContractId = const {},
    String sortBy = 'default',
  }) {
    var result = list;
    final now = DateTime.now();

    // 1. Status Filter
    if (filter != 'all') {
      result = result.where((summary) {
        return summary.contracts.any((c) => c.statusAt(now) == filter);
      }).toList();
    }

    // 2. Date Filter
    if (dateFilter != 'all_dates') {
      result = result.where((summary) {
        return summary.contracts.any((c) => _matchesDateFilter(
          c,
          dateFilter,
          now,
          nextDueByContractId: nextDueByContractId,
          customFrom: customFrom,
          customTo: customTo,
        ));
      }).toList();
    }

    // 3. Search Query (Customer name, phone, contract ID, guarantor, or item)
    final q = query.trim();
    if (q.isNotEmpty) {
      final lowerQ = q.toLowerCase();
      result = result.where((summary) {
        if (ArabicTextHelper.containsNormalized(summary.customerName, q)) {
          return true;
        }
        if (summary.customerPhone.contains(q)) return true;
        if (summary.customerId.toLowerCase().contains(lowerQ)) return true;
        return summary.contracts.any(
          (c) =>
              c.id.toLowerCase().contains(lowerQ) ||
              (c.secondaryPhone?.contains(q) ?? false) ||
              (c.guarantorPhone?.contains(q) ?? false) ||
              (c.guarantorName != null &&
                  ArabicTextHelper.containsNormalized(c.guarantorName!, q)) ||
              (c.productDescription != null &&
                  ArabicTextHelper.containsNormalized(
                    c.productDescription!,
                    q,
                  )),
        );
      }).toList();
    }

    // 4. Sort
    if (sortBy != 'default') {
      final today = DateTime(now.year, now.month, now.day);
      result = List<CustomerInstallmentsSummary>.from(result);
      switch (sortBy) {
        case 'most_overdue':
          int? groupOverdue(CustomerInstallmentsSummary s) {
            int? best;
            for (final c in s.contracts) {
              final d = _contractOverdueDays(
                c,
                today,
                nextDueByContractId: nextDueByContractId,
              );
              if (d != null && (best == null || d > best)) best = d;
            }
            return best;
          }
          result.sort((a, b) => _compareNullableDesc(groupOverdue(a), groupOverdue(b)));
          break;
        case 'soonest_due':
          DateTime? groupNextDue(CustomerInstallmentsSummary s) {
            DateTime? earliest;
            for (final c in s.contracts) {
              final d = _contractNextDue(
                c,
                nextDueByContractId: nextDueByContractId,
              );
              if (d != null && (earliest == null || d.isBefore(earliest))) {
                earliest = d;
              }
            }
            return earliest;
          }
          result.sort((a, b) => _compareNullableAscDate(groupNextDue(a), groupNextDue(b)));
          break;
        case 'highest_remaining':
          result.sort(
            (a, b) => b.totalRemainingPiasters.compareTo(a.totalRemainingPiasters),
          );
          break;
      }
    }

    return result;
  }
}
