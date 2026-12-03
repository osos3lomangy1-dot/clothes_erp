import 'package:drift/drift.dart';
import 'package:equatable/equatable.dart';

import '../database/app_database.dart';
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

class AnomalyAlert extends Equatable {
  final AnomalySeverity severity;
  final AnomalyType type;
  final String title;
  final String detail;
  final DateTime occurredAt;

  const AnomalyAlert({
    required this.severity,
    this.type = AnomalyType.general,
    required this.title,
    required this.detail,
    required this.occurredAt,
  });

  @override
  List<Object?> get props => [severity, type, title, detail, occurredAt];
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

    // 1. Shift closing differences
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
      alerts.add(
        AnomalyAlert(
          severity:
              absDiff >= 10000 ? AnomalySeverity.critical : AnomalySeverity.warning,
          type: AnomalyType.shiftDifference,
          title: isShortage ? 'عجز عند إغلاق وردية' : 'زيادة عند إغلاق وردية',
          detail:
              '${isShortage ? 'عجز' : 'زيادة'} بمبلغ ${Money(absDiff).toDisplay()} ج.م في وردية #$shortId',
          occurredAt: s.closedAt!,
        ),
      );
    }

    // 2. Negative inventory adjustments
    final negAdjustments = await (_db.select(_db.inventoryLogs)
          ..where(
            (l) =>
                l.type.equals('adjustment') &
                l.qtyDelta.isSmallerThanValue(0) &
                l.createdAt.isBiggerOrEqualValue(cutoff),
          ))
        .get();
    if (negAdjustments.isNotEmpty) {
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
        ),
      );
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

    final salesTotal = periodSales.fold<int>(0, (sum, s) => sum + s.total);
    final returnsTotal = periodReturns.fold<int>(
      0,
      (sum, r) => sum + r.refundAmount,
    );
    if (returnsTotal > 0) {
      final latestReturnAt = periodReturns
          .map((r) => r.date)
          .reduce((a, b) => a.isAfter(b) ? a : b);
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
        ),
      );
    }

    final waiverLogs = await (_db.select(_db.auditLogs)
          ..where(
            (a) =>
                a.action.equals('installment_waiver_discount') &
                a.createdAt.isBiggerOrEqualValue(cutoff),
          ))
        .get();
    if (waiverLogs.isNotEmpty) {
      final latestWaiverAt = waiverLogs
          .map((a) => a.createdAt)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      alerts.add(
        AnomalyAlert(
          severity: AnomalySeverity.info,
          type: AnomalyType.installmentWaiver,
          title: 'خصومات سماح / إعفاء أقساط',
          detail:
              'تم تسجيل ${waiverLogs.length} عملية سماح/إعفاء في سجل المراجعة خلال آخر $days يوماً',
          occurredAt: latestWaiverAt,
        ),
      );
    }

    alerts.sort((a, b) {
      final sev = b.severity.index.compareTo(a.severity.index);
      if (sev != 0) return sev;
      return b.occurredAt.compareTo(a.occurredAt);
    });
    return alerts;
  }
}

