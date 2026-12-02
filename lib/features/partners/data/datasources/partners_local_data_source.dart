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

  const ProfitSummary({
    required this.totalRevenue,
    required this.totalCost,
    required this.grossProfit,
    required this.totalExpenses,
    required this.netProfit,
  });
}

abstract class PartnersLocalDataSource {
  Future<List<PartnerEntity>> getPartners();
  Future<void> savePartner(PartnerEntity partner);
  Future<void> deletePartner(String id);
  Future<ProfitSummary> getProfitSummary({DateTime? from, DateTime? to});
}

@LazySingleton(as: PartnersLocalDataSource)
class PartnersLocalDataSourceImpl implements PartnersLocalDataSource {
  final AppDatabase _db;
  final AccountingPeriodLockService? _periodLock;
  final _uuid = const Uuid();
  static const String _storageKey = 'partners_registry';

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
    final current = await getPartners();
    final id = partner.id.isNotEmpty ? partner.id : _uuid.v4();
    final toSave = partner.copyWith(id: id);

    final idx = current.indexWhere((p) => p.id == id);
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
  Future<ProfitSummary> getProfitSummary({DateTime? from, DateTime? to}) async {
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

    final netProfit = grossProfit - totalExpenses;

    return ProfitSummary(
      totalRevenue: totalRevenue,
      totalCost: totalCost,
      grossProfit: grossProfit,
      totalExpenses: totalExpenses,
      netProfit: netProfit,
    );
  }
}
