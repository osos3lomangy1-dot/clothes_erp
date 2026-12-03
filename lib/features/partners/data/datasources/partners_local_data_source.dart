import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:injectable/injectable.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/accounting_period_lock_service.dart';
import '../../domain/entities/partner_entity.dart';

class ProfitSummary {
  final int totalRevenue;
  final int totalCost;
  final int grossProfit;
  final int totalExpenses;
  final int netProfit;
  final int installmentCollectedProfit;
  final int legacyInstallmentCollections;

  const ProfitSummary({
    required this.totalRevenue,
    required this.totalCost,
    required this.grossProfit,
    required this.totalExpenses,
    required this.netProfit,
    this.installmentCollectedProfit = 0,
    this.legacyInstallmentCollections = 0,
  });
}

class StoreCapitalSnapshot {
  final int inventoryCostValue;
  final int activeInstallmentsRemaining;
  final int legalCaseInstallmentsRemaining;
  final int cashTreasuryNet;
  final int suppliersBalance;
  final DateTime computedAt;
  final bool includeLegalCases;

  const StoreCapitalSnapshot({
    required this.inventoryCostValue,
    required this.activeInstallmentsRemaining,
    required this.legalCaseInstallmentsRemaining,
    required this.cashTreasuryNet,
    required this.suppliersBalance,
    required this.computedAt,
    this.includeLegalCases = false,
  });

  int totalCapital({bool? withLegalCases}) {
    final useLegal = withLegalCases ?? includeLegalCases;
    return inventoryCostValue +
        activeInstallmentsRemaining +
        (useLegal ? legalCaseInstallmentsRemaining : 0) +
        cashTreasuryNet -
        suppliersBalance;
  }

  Map<String, dynamic> toJson() => {
        'inventoryCostValue': inventoryCostValue,
        'activeInstallmentsRemaining': activeInstallmentsRemaining,
        'legalCaseInstallmentsRemaining': legalCaseInstallmentsRemaining,
        'cashTreasuryNet': cashTreasuryNet,
        'suppliersBalance': suppliersBalance,
        'computedAt': computedAt.toIso8601String(),
        'includeLegalCases': includeLegalCases,
      };

  factory StoreCapitalSnapshot.fromJson(Map<String, dynamic> json) =>
      StoreCapitalSnapshot(
        inventoryCostValue: (json['inventoryCostValue'] as num?)?.toInt() ?? 0,
        activeInstallmentsRemaining:
            (json['activeInstallmentsRemaining'] as num?)?.toInt() ?? 0,
        legalCaseInstallmentsRemaining:
            (json['legalCaseInstallmentsRemaining'] as num?)?.toInt() ?? 0,
        cashTreasuryNet: (json['cashTreasuryNet'] as num?)?.toInt() ?? 0,
        suppliersBalance: (json['suppliersBalance'] as num?)?.toInt() ?? 0,
        computedAt: DateTime.tryParse(json['computedAt'] as String? ?? '') ??
            DateTime.now(),
        includeLegalCases: json['includeLegalCases'] as bool? ?? false,
      );
}

abstract class PartnersLocalDataSource {
  Future<List<PartnerEntity>> getPartners();
  Future<void> savePartner(PartnerEntity partner);
  Future<void> deletePartner(String id);
  Future<ProfitSummary> getProfitSummary({
    DateTime? from,
    DateTime? to,
    bool includeCollectedInstallments = false,
  });
  Future<StoreCapitalSnapshot> computeStoreCapitalSnapshot();
  Future<void> saveCapitalSnapshot(StoreCapitalSnapshot snapshot);
  Future<StoreCapitalSnapshot?> getSavedCapitalSnapshot();
  Future<bool> getIncludeInstallmentProfitSetting();
  Future<void> setIncludeInstallmentProfitSetting(bool value);
}

@LazySingleton(as: PartnersLocalDataSource)
class PartnersLocalDataSourceImpl implements PartnersLocalDataSource {
  final AppDatabase _db;
  final AccountingPeriodLockService? _periodLock;
  final _uuid = const Uuid();
  static const String _storageKey = 'partners_registry';
  static const String capitalSnapshotMetaKey = 'partners.capital_snapshot';
  static const String includeInstallmentProfitMetaKey =
      'partners.include_installment_profit';

  PartnersLocalDataSourceImpl(this._db, [this._periodLock]);

  AccountingPeriodLockService? get _lock =>
      _periodLock ??
      (getIt.isRegistered<AccountingPeriodLockService>()
          ? getIt<AccountingPeriodLockService>()
          : null);

  @override
  Future<List<PartnerEntity>> getPartners() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(_storageKey)))
        .getSingleOrNull();

    if (row == null || row.value.trim().isEmpty) {
      return [];
    }

    try {
      final List<dynamic> decoded = jsonDecode(row.value);
      return decoded.map((e) => PartnerEntity.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _persist(List<PartnerEntity> list) async {
    final encoded = jsonEncode(list.map((e) => e.toJson()).toList());
    final now = DateTime.now();

    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: _storageKey,
            value: encoded,
            updatedAt: now,
          ),
        );
  }

  @override
  Future<void> savePartner(PartnerEntity partner) async {
    if (partner.name.trim().isEmpty) {
      throw ArgumentError('اسم الشريك مطلوب');
    }
    if (partner.capital < 0) {
      throw ArgumentError('رأس المال لا يمكن أن يكون سالباً');
    }
    if (partner.profitMode == 'fixed_roi') {
      if (partner.roiPercentage <= 0) {
        throw ArgumentError('معدل العائد السنوي يجب أن يكون أكبر من الصفر');
      }
    } else {
      if (partner.percentage <= 0 || partner.percentage > 100.0) {
        throw ArgumentError('نسبة الشريك يجب أن تكون أكبر من 0% ولا تتجاوز 100%');
      }
    }

    final current = await getPartners();
    final id = partner.id.isNotEmpty ? partner.id : _uuid.v4();
    final toSave = partner.copyWith(id: id);

    final idx = current.indexWhere((p) => p.id == id);
    if (toSave.profitMode != 'fixed_roi') {
      final otherTotalPercentage = current
          .where((p) => p.id != id && p.profitMode != 'fixed_roi')
          .fold<double>(0.0, (sum, p) => sum + p.percentage);
      if (otherTotalPercentage + toSave.percentage > 100.001) {
        final available = (100.0 - otherTotalPercentage).clamp(0.0, 100.0);
        throw ArgumentError(
          'مجموع نسب الشركاء لا يمكن أن يتجاوز 100% (المتاح: ${available.toStringAsFixed(1)}%)',
        );
      }
    }
    final lock = _lock;
    if (lock != null) {
      final oldIds = idx >= 0
          ? current[idx].withdrawals.map((w) => w.id).toSet()
          : <String>{};
      final newIds = toSave.withdrawals.map((w) => w.id).toSet();
      for (final w in toSave.withdrawals) {
        if (!oldIds.contains(w.id)) {
          await lock.assertUnlocked(w.date, actionLabel: 'تسجيل سحب شريك');
        }
      }
      if (idx >= 0) {
        for (final w in current[idx].withdrawals) {
          if (!newIds.contains(w.id)) {
            await lock.assertUnlocked(w.date, actionLabel: 'حذف سحب شريك');
          }
        }
      }
    }
    if (idx >= 0) {
      current[idx] = toSave;
    } else {
      current.add(toSave);
    }

    await _persist(current);
  }

  @override
  Future<void> deletePartner(String id) async {
    final current = await getPartners();
    current.removeWhere((p) => p.id == id);
    await _persist(current);
  }

  @override
  Future<ProfitSummary> getProfitSummary({
    DateTime? from,
    DateTime? to,
    bool includeCollectedInstallments = false,
  }) async {
    // 1. Sales Revenue (exclude deleted, cancelled, and unrealized installment sales)
    var salesQ = _db.select(_db.sales)
      ..where((s) => s.deletedAt.isNull() & s.status.isNotValue('cancelled'));
    if (from != null) salesQ = salesQ..where((s) => s.date.isBiggerOrEqualValue(from));
    if (to != null) salesQ = salesQ..where((s) => s.date.isSmallerOrEqualValue(to));
    final allSales = await salesQ.get();

    final installmentContracts = await (_db.select(_db.customerInstallments)
          ..where((ci) => ci.deletedAt.isNull()))
        .get();
    final installmentSaleIds = installmentContracts.map((ci) => ci.saleId).toSet();
    final sales = allSales
        .where((s) => !installmentSaleIds.contains(s.id) && s.paymentMethod != 'installment')
        .toList();
    final salesRevenue = sales.fold<int>(0, (sum, s) => sum + s.total);

    // 2. Cost of Goods Sold from SaleItems (costSnapshot at time of sale)
    final saleIds = sales.map((s) => s.id).toSet();
    final items = saleIds.isEmpty
        ? <SaleItem>[]
        : await (_db.select(_db.saleItems)..where((i) => i.saleId.isIn(saleIds))).get();
    final salesCost = items.fold<int>(0, (sum, i) => sum + (i.costSnapshot * i.qty));

    // 2b. Deduct returns (refund amount from revenue, returned COGS from cost)
    var retQ = _db.select(_db.returns)..where((r) => r.deletedAt.isNull());
    if (from != null) retQ = retQ..where((r) => r.date.isBiggerOrEqualValue(from));
    if (to != null) retQ = retQ..where((r) => r.date.isSmallerOrEqualValue(to));
    final allReturns = await retQ.get();
    final nonInstallmentReturns = allReturns
        .where((r) => r.saleId == null || !installmentSaleIds.contains(r.saleId))
        .toList();
    final returnsRefund =
        nonInstallmentReturns.fold<int>(0, (sum, r) => sum + r.refundAmount);
    int returnedCost = 0;
    if (nonInstallmentReturns.isNotEmpty) {
      final retIds = nonInstallmentReturns.map((r) => r.id).toList();
      final retItems = await (_db.select(_db.returnItems)
            ..where((ri) => ri.returnId.isIn(retIds)))
          .get();
      final retSaleItemIds =
          retItems.map((ri) => ri.saleItemId).whereType<String>().toSet().toList();
      final Map<String, int> snapMap = {};
      if (retSaleItemIds.isNotEmpty) {
        final sis = await (_db.select(_db.saleItems)
              ..where((si) => si.id.isIn(retSaleItemIds)))
            .get();
        for (final si in sis) {
          snapMap[si.id] = si.costSnapshot;
        }
      }
      final retVariantIds = retItems.map((ri) => ri.variantId).toSet().toList();
      final Map<String, int> varCostMap = {};
      if (retVariantIds.isNotEmpty) {
        final vs = await (_db.select(_db.productVariants)
              ..where((v) => v.id.isIn(retVariantIds)))
            .get();
        for (final v in vs) {
          varCostMap[v.id] = v.costPrice;
        }
      }
      for (final ri in retItems) {
        final snap = ri.saleItemId != null ? (snapMap[ri.saleItemId!] ?? 0) : 0;
        final unitCost = snap > 0 ? snap : (varCostMap[ri.variantId] ?? 0);
        returnedCost += unitCost * ri.qty;
      }
    }

    // 2c. Delivered repair tickets revenue & parts cost (matching Reports)
    var repQ = _db.select(_db.repairTickets)
      ..where((r) => r.status.equals('delivered') & r.deletedAt.isNull());
    if (from != null) repQ = repQ..where((r) => r.deliveredAt.isBiggerOrEqualValue(from));
    if (to != null) repQ = repQ..where((r) => r.deliveredAt.isSmallerOrEqualValue(to));
    final deliveredRepairs = await repQ.get();
    final repairRevenue =
        deliveredRepairs.fold<int>(0, (sum, r) => sum + r.finalCost);
    final repairPartsCost =
        deliveredRepairs.fold<int>(0, (sum, r) => sum + r.partsCost);

    final totalRevenue = salesRevenue + repairRevenue - returnsRefund;
    final totalCost = salesCost + repairPartsCost - returnedCost;
    final grossProfit = totalRevenue - totalCost;

    // 3. Expenses (Operating expenses only)
    var expQ = _db.select(_db.expenses)..where((e) => e.deletedAt.isNull() & e.kind.equals('operating'));
    if (from != null) expQ = expQ..where((e) => e.expenseDate.isBiggerOrEqualValue(from));
    if (to != null) expQ = expQ..where((e) => e.expenseDate.isSmallerOrEqualValue(to));
    final expenses = await expQ.get();
    final totalExpenses = expenses.fold<int>(0, (sum, e) => sum + e.amount);

    final baseNetProfit = grossProfit - totalExpenses;

    int installmentCollectedProfit = 0;
    int legacyInstallmentCollections = 0;

    if (installmentContracts.isNotEmpty) {
      final instSaleIdsList = installmentSaleIds.toList();
      final instSales = instSaleIdsList.isEmpty
          ? <Sale>[]
          : await (_db.select(_db.sales)
                ..where((s) =>
                    s.id.isIn(instSaleIdsList) &
                    s.deletedAt.isNull() &
                    s.status.isNotValue('cancelled')))
              .get();
      final instSaleMap = <String, Sale>{for (final s in instSales) s.id: s};

      final instSaleItems = instSaleIdsList.isEmpty
          ? <SaleItem>[]
          : await (_db.select(_db.saleItems)
                ..where((si) => si.saleId.isIn(instSaleIdsList)))
              .get();
      final instSaleItemsBySale = <String, List<SaleItem>>{};
      for (final si in instSaleItems) {
        instSaleItemsBySale.putIfAbsent(si.saleId, () => []).add(si);
      }

      final contractIds = installmentContracts.map((c) => c.id).toList();
      final allInstPayments = contractIds.isEmpty
          ? <InstallmentPayment>[]
          : await (_db.select(_db.installmentPayments)
                ..where((p) =>
                    p.customerInstallmentId.isIn(contractIds) &
                    p.deletedAt.isNull()))
              .get();
      final paymentsByContract = <String, List<InstallmentPayment>>{};
      for (final p in allInstPayments) {
        paymentsByContract
            .putIfAbsent(p.customerInstallmentId, () => [])
            .add(p);
      }

      bool inRange(DateTime dt) {
        if (from != null && dt.isBefore(from)) return false;
        if (to != null && dt.isAfter(to)) return false;
        return true;
      }

      final statusOverrides = await _loadInstallmentStatusOverrides();

      for (final ci in installmentContracts) {
        final effectiveStatus =
            (ci.status == 'legal_case' || ci.status == 'written_off')
                ? ci.status
                : (statusOverrides[ci.id] ?? ci.status);
        if (effectiveStatus == 'cancelled') continue;
        final sale = instSaleMap[ci.saleId];
        final saleItems = instSaleItemsBySale[ci.saleId] ?? const <SaleItem>[];
        final isLegacy =
            ci.saleId.toUpperCase().contains('MIGRATION') ||
            sale == null ||
            saleItems.isEmpty;
        final payments =
            paymentsByContract[ci.id] ?? const <InstallmentPayment>[];
        final periodPayments = payments
            .where((p) => inRange(p.paidAt))
            .fold<int>(0, (sum, p) => sum + p.amountPiasters);

        if (isLegacy) {
          legacyInstallmentCollections += periodPayments;
          continue;
        }

        if (!includeCollectedInstallments) continue;

        final itemsCost = saleItems.fold<int>(
          0,
          (sum, si) => sum + (si.costSnapshot * si.qty),
        );
        final totalObligation = ci.totalPiasters;
        final downPaymentInPeriod =
            inRange(sale.date) ? ci.downPaymentPiasters : 0;
        final periodCollectedCash = downPaymentInPeriod + periodPayments;
        final totalCollectedAllTime =
            ci.downPaymentPiasters +
            payments.fold<int>(0, (sum, p) => sum + p.amountPiasters);

        if (effectiveStatus == 'written_off' ||
            effectiveStatus == 'cancelled_bad_debt') {
          if (totalCollectedAllTime < itemsCost) {
            if ((from == null && to == null) ||
                inRange(ci.updatedAt) ||
                periodCollectedCash > 0) {
              installmentCollectedProfit -= (itemsCost - totalCollectedAllTime);
            }
          } else if (periodCollectedCash > 0 && totalObligation > 0) {
            final contractProfit = totalObligation - itemsCost;
            final ratio =
                (periodCollectedCash / totalObligation).clamp(0.0, 1.0);
            installmentCollectedProfit += (contractProfit * ratio).round();
          }
        } else if (effectiveStatus == 'legal_case') {
          if (periodCollectedCash > 0 && totalObligation > 0) {
            final contractProfit = totalObligation - itemsCost;
            final ratio =
                (periodCollectedCash / totalObligation).clamp(0.0, 1.0);
            installmentCollectedProfit += (contractProfit * ratio).round();
          }
        } else {
          if (periodCollectedCash > 0 && totalObligation > 0) {
            final contractProfit = totalObligation - itemsCost;
            final ratio =
                (periodCollectedCash / totalObligation).clamp(0.0, 1.0);
            installmentCollectedProfit += (contractProfit * ratio).round();
          }
        }
      }
    }

    final effectiveInstallmentProfit =
        includeCollectedInstallments ? installmentCollectedProfit : 0;
    final netProfit = baseNetProfit + effectiveInstallmentProfit;

    return ProfitSummary(
      totalRevenue: totalRevenue,
      totalCost: totalCost,
      grossProfit: grossProfit,
      totalExpenses: totalExpenses,
      netProfit: netProfit,
      installmentCollectedProfit: effectiveInstallmentProfit,
      legacyInstallmentCollections: legacyInstallmentCollections,
    );
  }

  Future<Map<String, String>> _loadInstallmentStatusOverrides() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('installment_promissory_notes')))
        .getSingleOrNull();
    if (row == null || row.value.isEmpty) return const {};
    try {
      final decoded = jsonDecode(row.value);
      if (decoded is! Map) return const {};
      final result = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          final override = (entry.value as Map)['statusOverride'];
          if (override is String && override.isNotEmpty) {
            result[entry.key.toString()] = override;
          }
        }
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<StoreCapitalSnapshot> computeStoreCapitalSnapshot() async {
    final variants = await (_db.select(_db.productVariants)
          ..where((v) => v.deletedAt.isNull() & v.quantity.isBiggerThanValue(0)))
        .get();
    final inventoryCostValue = variants.fold<int>(
      0,
      (sum, v) => sum + (v.quantity * v.costPrice),
    );

    final contracts = await (_db.select(_db.customerInstallments)
          ..where((ci) => ci.deletedAt.isNull()))
        .get();
    final statusOverrides = await _loadInstallmentStatusOverrides();
    int activeInstallmentsRemaining = 0;
    int legalCaseInstallmentsRemaining = 0;
    for (final ci in contracts) {
      if (ci.remainingPiasters <= 0) continue;
      final effectiveStatus =
          (ci.status == 'legal_case' || ci.status == 'written_off')
              ? ci.status
              : (statusOverrides[ci.id] ?? ci.status);
      if (effectiveStatus == 'cancelled' ||
          effectiveStatus == 'written_off' ||
          effectiveStatus == 'cancelled_bad_debt' ||
          effectiveStatus == 'completed') {
        continue;
      }
      if (effectiveStatus == 'legal_case') {
        legalCaseInstallmentsRemaining += ci.remainingPiasters;
      } else {
        activeInstallmentsRemaining += ci.remainingPiasters;
      }
    }

    final movements = await (_db.select(_db.cashMovements)
          ..where((m) => m.deletedAt.isNull()))
        .get();
    int cashTreasuryNet = 0;
    for (final m in movements) {
      if (m.direction == 'in') {
        cashTreasuryNet += m.amountPiasters;
      } else if (m.direction == 'out') {
        cashTreasuryNet -= m.amountPiasters;
      }
    }

    final suppliers = await (_db.select(_db.suppliers)
          ..where((s) => s.deletedAt.isNull()))
        .get();
    final suppliersBalance =
        suppliers.fold<int>(0, (sum, s) => sum + s.balance);

    return StoreCapitalSnapshot(
      inventoryCostValue: inventoryCostValue,
      activeInstallmentsRemaining: activeInstallmentsRemaining,
      legalCaseInstallmentsRemaining: legalCaseInstallmentsRemaining,
      cashTreasuryNet: cashTreasuryNet,
      suppliersBalance: suppliersBalance,
      computedAt: DateTime.now(),
    );
  }

  @override
  Future<void> saveCapitalSnapshot(StoreCapitalSnapshot snapshot) async {
    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: capitalSnapshotMetaKey,
            value: jsonEncode(snapshot.toJson()),
            updatedAt: DateTime.now(),
          ),
        );
  }

  @override
  Future<StoreCapitalSnapshot?> getSavedCapitalSnapshot() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(capitalSnapshotMetaKey)))
        .getSingleOrNull();
    if (row == null || row.value.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(row.value) as Map<String, dynamic>;
      return StoreCapitalSnapshot.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> getIncludeInstallmentProfitSetting() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(includeInstallmentProfitMetaKey)))
        .getSingleOrNull();
    return row?.value == 'true';
  }

  @override
  Future<void> setIncludeInstallmentProfitSetting(bool value) async {
    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: includeInstallmentProfitMetaKey,
            value: value ? 'true' : 'false',
            updatedAt: DateTime.now(),
          ),
        );
  }
}
