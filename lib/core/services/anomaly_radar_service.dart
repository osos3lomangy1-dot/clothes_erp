import 'package:drift/drift.dart';
import 'package:equatable/equatable.dart';

import '../database/app_database.dart';
import '../di/injection.dart';
import '../features/feature_gate.dart';
import '../utils/money.dart';

enum AnomalySeverity { info, warning, critical }

enum AnomalyType {
  shiftDifference,
  inventoryAdjustment,
  returnsAnomaly,
  largeDiscount,
  installmentWaiver,
  general,
}

class AnomalyEvidenceItem extends Equatable {
  final String title;
  final String subtitle;
  final DateTime occurredAt;
  final String? targetId;

  const AnomalyEvidenceItem({
    required this.title,
    required this.subtitle,
    required this.occurredAt,
    this.targetId,
  });

  @override
  List<Object?> get props => [title, subtitle, occurredAt, targetId];
}

class AnomalyAlert extends Equatable {
  final AnomalySeverity severity;
  final AnomalyType type;
  final String title;
  final String detail;
  final DateTime occurredAt;
  final List<AnomalyEvidenceItem> items;

  const AnomalyAlert({
    required this.severity,
    this.type = AnomalyType.general,
    required this.title,
    required this.detail,
    required this.occurredAt,
    this.items = const [],
  });

  @override
  List<Object?> get props => [severity, type, title, detail, occurredAt, items];
}

class AnomalyRadarService {
  static const Set<String> watchedTableNames = {
    'shifts',
    'sales',
    'returns',
    'inventory_logs',
    'audit_logs',
    'customer_installments',
    'installment_payments',
  };

  /// Emits whenever any anomaly-relevant table in [db] is updated.
  static Stream<void> watchDatabaseChanges(AppDatabase db) {
    return db
        .tableUpdates()
        .where((updates) => updates.any((u) => watchedTableNames.contains(u.table)))
        .map((_) {});
  }

  final AppDatabase _db;

  AnomalyRadarService(this._db);

  Future<List<AnomalyAlert>> scanRecentAnomalies({
    int days = 30,
    DateTime? now,
  }) async {
    final refNow = now ?? DateTime.now();
    final cutoff = refNow.subtract(Duration(days: days));
    final alerts = <AnomalyAlert>[];

    // Preload users map for readable staff labels when available
    final userRows = await _db.select(_db.users).get();
    final userNamesById = <String, String>{
      for (final u in userRows) u.id: u.displayName,
    };

    Map<String, bool>? features;
    if (getIt.isRegistered<FeatureGate>()) {
      features = await getIt<FeatureGate>().getFeatures();
    }
    final shiftsEnabled = features == null
        ? true
        : (features[FeatureKeys.shifts] ?? true);
    final inventoryLogsEnabled = features == null
        ? true
        : (features[FeatureKeys.inventoryLogs] ?? true);
    final installmentsEnabled = features == null
        ? true
        : (features[FeatureKeys.installments] ?? false);

    // 1. Shift closing differences
    if (shiftsEnabled) {
      final closedShifts = await (_db.select(_db.shifts)
            ..where(
              (s) =>
                  s.closedAt.isNotNull() &
                  s.deletedAt.isNull() &
                  s.closedAt.isBiggerOrEqualValue(cutoff),
            ))
          .get();
      for (final s in closedShifts) {
        final diff = s.difference ?? 0;
        if (diff == 0) continue;
        final absDiff = diff.abs();
        final isShortage = diff < 0;
        final shortId =
            s.id.length > 6 ? s.id.substring(0, 6).toUpperCase() : s.id;
        final cashierName = userNamesById[s.cashierId] ?? s.cashierId;
        final kindLabel = isShortage ? 'عجز' : 'زيادة';
        alerts.add(
          AnomalyAlert(
            severity:
                absDiff >= 10000 ? AnomalySeverity.critical : AnomalySeverity.warning,
            type: AnomalyType.shiftDifference,
            title: isShortage ? 'عجز عند إغلاق وردية' : 'زيادة عند إغلاق وردية',
            detail: '$kindLabel بمبلغ ${Money(absDiff).toDisplay()} ج.م في وردية #$shortId',
            occurredAt: s.closedAt!,
            items: [
              AnomalyEvidenceItem(
                title: 'وردية #$shortId — $cashierName',
                subtitle: '$kindLabel بمبلغ ${Money(absDiff).toDisplay()} ج.م',
                occurredAt: s.closedAt!,
                targetId: s.id,
              ),
            ],
          ),
        );
      }
    }

    // 2. Negative inventory adjustments
    if (inventoryLogsEnabled) {
      final negAdjustments = await (_db.select(_db.inventoryLogs)
            ..where(
              (l) =>
                  l.type.equals('adjustment') &
                  l.qtyDelta.isSmallerThanValue(0) &
                  l.createdAt.isBiggerOrEqualValue(cutoff),
            ))
          .get();
      if (negAdjustments.isNotEmpty) {
        final variantIds = negAdjustments.map((l) => l.variantId).toSet().toList();
        final variantRows = variantIds.isEmpty
            ? const <ProductVariant>[]
            : await (_db.select(_db.productVariants)
                  ..where((v) => v.id.isIn(variantIds)))
                .get();
        final variantById = {for (final v in variantRows) v.id: v};
        final productIds = variantRows.map((v) => v.productId).toSet().toList();
        final productRows = productIds.isEmpty
            ? const <Product>[]
            : await (_db.select(_db.products)
                  ..where((p) => p.id.isIn(productIds)))
                .get();
        final productNameById = {for (final p in productRows) p.id: p.name};

        final sortedAdj = List<InventoryLog>.from(negAdjustments)
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        final adjItems = sortedAdj.map((l) {
          final v = variantById[l.variantId];
          final prodName = v != null ? productNameById[v.productId] : null;
          final itemTitle = (v != null && prodName != null)
              ? '$prodName (${v.color} - ${v.size})'
              : (v != null ? v.sku : 'صنف #${l.variantId}');
          final reasonText =
              (l.reason != null && l.reason!.trim().isNotEmpty)
                  ? l.reason!.trim()
                  : l.refType;
          return AnomalyEvidenceItem(
            title: itemTitle,
            subtitle: 'الكمية: ${l.qtyDelta} قطعة · السبب: $reasonText',
            occurredAt: l.createdAt,
            targetId: l.variantId,
          );
        }).toList();

        final totalUnits = negAdjustments.fold<int>(
          0,
          (sum, l) => sum + l.qtyDelta.abs(),
        );
        final latestAt = negAdjustments
            .map((l) => l.createdAt)
            .reduce((a, b) => a.isAfter(b) ? a : b);
        alerts.add(
          AnomalyAlert(
            severity:
                totalUnits >= 10 ? AnomalySeverity.critical : AnomalySeverity.warning,
            type: AnomalyType.inventoryAdjustment,
            title: 'تسويات مخزون بالنقص',
            detail:
                'تم تسجيل ${negAdjustments.length} عملية تسوية بنقص إجمالي $totalUnits قطعة خلال آخر $days يوماً',
            occurredAt: latestAt,
            items: adjItems,
          ),
        );
      }
    }

    // 3. Sales & High Returns (> 15% of period sales, or large single return)
    final periodSales = await (_db.select(_db.sales)
          ..where(
            (s) =>
                s.deletedAt.isNull() &
                s.status.isNotValue('cancelled') &
                s.date.isBiggerOrEqualValue(cutoff),
          ))
        .get();
    final periodReturns = await (_db.select(_db.returns)
          ..where(
            (r) => r.deletedAt.isNull() & r.date.isBiggerOrEqualValue(cutoff),
          ))
        .get();

    final saleRefById = <String, String>{
      for (final s in periodSales) s.id: s.shortRef,
    };

    final salesTotal = periodSales.fold<int>(0, (sum, s) => sum + s.total);
    final returnsTotal = periodReturns.fold<int>(
      0,
      (sum, r) => sum + r.refundAmount,
    );
    if (returnsTotal > 0) {
      final latestReturnAt = periodReturns
          .map((r) => r.date)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      final missingSaleIds = periodReturns
          .map((r) => r.saleId)
          .whereType<String>()
          .where((id) => !saleRefById.containsKey(id))
          .toSet()
          .toList();
      if (missingSaleIds.isNotEmpty) {
        final extraSales = await (_db.select(_db.sales)
              ..where((s) => s.id.isIn(missingSaleIds)))
            .get();
        for (final s in extraSales) {
          saleRefById[s.id] = s.shortRef;
        }
      }
      final sortedReturns = List<Return>.from(periodReturns)
        ..sort((a, b) => b.date.compareTo(a.date));
      final returnItems = sortedReturns.map((r) {
        final shortRet =
            r.id.length > 6 ? r.id.substring(0, 6).toUpperCase() : r.id;
        final saleRef = r.saleId != null ? saleRefById[r.saleId!] : null;
        return AnomalyEvidenceItem(
          title: saleRef != null
              ? 'مرتجع #$shortRet (فاتورة $saleRef)'
              : 'مرتجع #$shortRet',
          subtitle: 'قيمة المرتجع: ${Money(r.refundAmount).toDisplay()} ج.م · ${r.reason}',
          occurredAt: r.date,
          targetId: r.saleId ?? r.id,
        );
      }).toList();

      if (salesTotal > 0 && (returnsTotal / salesTotal) > 0.15) {
        final pct = ((returnsTotal / salesTotal) * 100).toStringAsFixed(1);
        alerts.add(
          AnomalyAlert(
            severity: AnomalySeverity.critical,
            type: AnomalyType.returnsAnomaly,
            title: 'نسبة مرتجعات مرتفعة',
            detail:
                'بلغت المرتجعات ${Money(returnsTotal).toDisplay()} ج.م ($pct% من مبيعات الفترة)',
            occurredAt: latestReturnAt,
            items: returnItems,
          ),
        );
      } else if (periodReturns.any((r) => r.refundAmount >= 200000) ||
          (salesTotal == 0 && returnsTotal > 0)) {
        alerts.add(
          AnomalyAlert(
            severity: AnomalySeverity.warning,
            type: AnomalyType.returnsAnomaly,
            title: 'مرتجع بقيمة مرتفعة',
            detail:
                'إجمالي مرتجعات الفترة ${Money(returnsTotal).toDisplay()} ج.م (${periodReturns.length} عملية)',
            occurredAt: latestReturnAt,
            items: returnItems,
          ),
        );
      }
    }

    // 4. Large discounts (>= 25% of subtotal) & installment waivers in audit_logs
    final largeDiscounts = periodSales
        .where(
          (s) => s.subtotal > 0 && (s.discountAmount * 100) >= (s.subtotal * 25),
        )
        .toList();
    if (largeDiscounts.isNotEmpty) {
      final discCustomerIds = largeDiscounts
          .map((s) => s.customerId)
          .whereType<String>()
          .toSet()
          .toList();
      final discCustomerRows = discCustomerIds.isEmpty
          ? const <Customer>[]
          : await (_db.select(_db.customers)
                ..where((c) => c.id.isIn(discCustomerIds)))
              .get();
      final discCustNameById = {
        for (final c in discCustomerRows) c.id: c.name,
      };
      final sortedDiscounts = List<Sale>.from(largeDiscounts)
        ..sort((a, b) => b.date.compareTo(a.date));
      final discItems = sortedDiscounts.map((s) {
        final custName =
            s.customerId != null ? discCustNameById[s.customerId!] : null;
        final pct = s.subtotal > 0
            ? ((s.discountAmount / s.subtotal) * 100).toStringAsFixed(0)
            : '0';
        return AnomalyEvidenceItem(
          title: custName != null
              ? 'فاتورة ${s.shortRef} — $custName'
              : 'فاتورة ${s.shortRef}',
          subtitle: 'خصم ${Money(s.discountAmount).toDisplay()} ج.م ($pct%)',
          occurredAt: s.date,
          targetId: s.id,
        );
      }).toList();

      final totalDisc = largeDiscounts.fold<int>(
        0,
        (sum, s) => sum + s.discountAmount,
      );
      final latestDiscAt = largeDiscounts
          .map((s) => s.date)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      alerts.add(
        AnomalyAlert(
          severity: AnomalySeverity.warning,
          type: AnomalyType.largeDiscount,
          title: 'خصومات كبيرة (>= 25%)',
          detail:
              'تم منح خصم >= 25% في ${largeDiscounts.length} فاتورة بإجمالي ${Money(totalDisc).toDisplay()} ج.م',
          occurredAt: latestDiscAt,
          items: discItems,
        ),
      );
    }

    if (installmentsEnabled) {
      final waiverLogs = await (_db.select(_db.auditLogs)
            ..where(
              (a) =>
                  a.action.equals('installment_waiver_discount') &
                  a.createdAt.isBiggerOrEqualValue(cutoff),
            ))
          .get();
      if (waiverLogs.isNotEmpty) {
        final contractIds = waiverLogs.map((a) => a.entityId).toSet().toList();
        final contractRows = contractIds.isEmpty
            ? const <CustomerInstallment>[]
            : await (_db.select(_db.customerInstallments)
                  ..where((c) => c.id.isIn(contractIds)))
                .get();
        final contractById = {for (final c in contractRows) c.id: c};
        final activeWaivers = waiverLogs.where((w) {
          final contract = contractById[w.entityId];
          if (contract == null ||
              contract.deletedAt != null ||
              contract.remainingPiasters <= 0 ||
              contract.status == 'completed' ||
              contract.status == 'cancelled' ||
              contract.status == 'written_off') {
            return false;
          }
          // Exclude initial/creation waivers recorded within 5 minutes of contract creation
          if (w.createdAt.difference(contract.createdAt).abs().inMinutes < 5) {
            return false;
          }
          return true;
        }).toList();

        if (activeWaivers.isNotEmpty) {
          final custIds = activeWaivers
              .map((w) => contractById[w.entityId]!.customerId)
              .toSet()
              .toList();
          final custRows = custIds.isEmpty
              ? const <Customer>[]
              : await (_db.select(_db.customers)
                    ..where((c) => c.id.isIn(custIds)))
                  .get();
          final custNameById = {for (final c in custRows) c.id: c.name};

          final sortedWaivers = List<AuditLog>.from(activeWaivers)
            ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
          final waiverItems = sortedWaivers.map((w) {
            final contract = contractById[w.entityId]!;
            final custName = custNameById[contract.customerId] ?? 'عميل';
            final staffName = userNamesById[w.userId] ?? w.userId;
            final oldRem = int.tryParse(w.oldValue ?? '');
            final newRem = int.tryParse(w.newValue ?? '');
            final waivedPiasters =
                (oldRem != null && newRem != null && oldRem > newRem)
                    ? (oldRem - newRem)
                    : null;
            final shortContractId = w.entityId.length > 8
                ? w.entityId.substring(0, 8).toUpperCase()
                : w.entityId;
            final amountText = waivedPiasters != null
                ? 'قيمة السماح: ${Money(waivedPiasters).toDisplay()} ج.م'
                : 'خصم سماح / إعفاء قسط';
            return AnomalyEvidenceItem(
              title: custName,
              subtitle: '$amountText · الموظف: $staffName · عقد #$shortContractId',
              occurredAt: w.createdAt,
              targetId: w.entityId,
            );
          }).toList();

          final latestWaiverAt = activeWaivers
              .map((a) => a.createdAt)
              .reduce((a, b) => a.isAfter(b) ? a : b);
          alerts.add(
            AnomalyAlert(
              severity: AnomalySeverity.info,
              type: AnomalyType.installmentWaiver,
              title: 'خصومات سماح / إعفاء أقساط',
              detail:
                  'تم تسجيل ${activeWaivers.length} عملية سماح/إعفاء على عقود سارية خلال آخر $days يوماً',
              occurredAt: latestWaiverAt,
              items: waiverItems,
            ),
          );
        }
      }
    }

    alerts.sort((a, b) {
      final sev = b.severity.index.compareTo(a.severity.index);
      if (sev != 0) return sev;
      return b.occurredAt.compareTo(a.occurredAt);
    });
    return alerts;
  }
}
