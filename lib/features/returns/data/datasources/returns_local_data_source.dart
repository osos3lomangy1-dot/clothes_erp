import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:injectable/injectable.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/database/branch_provider.dart';
import '../../../../core/database/tx_writer.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/accounting_period_lock_service.dart';
import '../../../inventory/data/datasources/inventory_local_data_source.dart';
import '../../../pos/domain/entities/payment_split.dart';
import '../../domain/entities/return_entity.dart';
import '../../domain/entities/return_item_entity.dart';

class ReturnableSaleRow {
  final Sale sale;
  final String? customerName;
  final String? customerPhone;

  const ReturnableSaleRow({
    required this.sale,
    this.customerName,
    this.customerPhone,
  });
}

abstract class ReturnsLocalDataSource {
  Future<void> processReturn({
    required String saleId,
    required List<ReturnItemEntity> items,
    required String reason,
    required String userId,
    String paymentMethod = 'cash',
    List<PaymentRefund>? refunds,
    bool isManagerOverride = false,
    String? overridePin,
  });
  Future<List<Sale>> getRecentSales({int limit = 20});
  Future<List<ReturnableSaleRow>> searchReturnableSales({
    String? query,
    int limit = 30,
  });
  Future<List<SaleItem>> getSaleItems(String saleId);
  Future<Sale?> getSaleByIdOrRef(String query);
  Future<Map<String, int>> getAlreadyReturnedQuantities(String saleId);
  Future<List<ReturnEntity>> getReturnsHistory({int limit = 50});
}

@LazySingleton(as: ReturnsLocalDataSource)
class ReturnsLocalDataSourceImpl implements ReturnsLocalDataSource {
  final AppDatabase _db;
  final BranchProvider _branchProvider;
  final TxWriter _tx;
  final InventoryLocalDataSource _inventory;
  final AccountingPeriodLockService? _periodLock;
  final _uuid = const Uuid();

  @visibleForTesting
  Future<void> Function()? onBeforeApplyStock;

  ReturnsLocalDataSourceImpl(
    this._db,
    this._branchProvider,
    this._tx,
    this._inventory, [
    this._periodLock,
  ]);

  AccountingPeriodLockService? get _lock =>
      _periodLock ??
      (getIt.isRegistered<AccountingPeriodLockService>()
          ? getIt<AccountingPeriodLockService>()
          : null);

  Future<String> _branchId() => _branchProvider.getBranchId();

  @override
  Future<Map<String, int>> getAlreadyReturnedQuantities(String saleId) async {
    final query = _db.select(_db.returnItems).join([
      innerJoin(_db.returns, _db.returns.id.equalsExp(_db.returnItems.returnId)),
    ])..where(_db.returns.saleId.equals(saleId) & _db.returns.deletedAt.isNull());

    final rows = await query.get();
    final Map<String, int> returnedMap = {};
    for (final row in rows) {
      final item = row.readTable(_db.returnItems);
      if (item.saleItemId != null && item.saleItemId!.isNotEmpty) {
        returnedMap[item.saleItemId!] = (returnedMap[item.saleItemId!] ?? 0) + item.qty;
      }
      returnedMap[item.variantId] = (returnedMap[item.variantId] ?? 0) + item.qty;
    }
    return returnedMap;
  }

  @override
  Future<void> processReturn({
    required String saleId,
    required List<ReturnItemEntity> items,
    required String reason,
    required String userId,
    String paymentMethod = 'cash',
    List<PaymentRefund>? refunds,
    bool isManagerOverride = false,
    String? overridePin,
  }) async {
    if (reason.trim().isEmpty) {
      throw Exception('Return reason is required');
    }
    if (items.isEmpty) {
      throw Exception('At least one item is required for a return');
    }

    for (final item in items) {
      if (item.qty <= 0) {
        throw Exception('الكمية المرتجعة يجب أن تكون أكبر من الصفر');
      }
    }

    final now = DateTime.now();
    final lock = _lock;
    if (lock != null) {
      final saleRow = await (_db.select(_db.sales)
            ..where((s) => s.id.equals(saleId)))
          .getSingleOrNull();
      if (saleRow != null) {
        await lock.assertUnlocked(
          saleRow.createdAt,
          actionLabel: 'إرجاع فاتورة',
        );
      }
    }
    final branchId = await _branchId();
    final returnId = _uuid.v4();
    final totalRefund = items.fold<int>(0, (sum, item) => sum + (item.refundUnitPrice * item.qty));
    var totalCostReversed = 0;
    final refundDistribution = <Map<String, dynamic>>[];

    await _tx.write(
      writeFn: () async {
        // 0. Block returns on invoices linked to active or overdue installment contracts (inside tx)
        final activeInstallments = await (_db.select(_db.customerInstallments)
              ..where(
                (c) =>
                    c.saleId.equals(saleId) &
                    c.deletedAt.isNull() &
                    c.status.isIn(const ['active', 'overdue']),
              ))
            .get();
        if (activeInstallments.isNotEmpty) {
          throw Exception(
            'هذه الفاتورة مرتبطة بعقد تقسيط نشط؛ يرجى تسوية أو إلغاء عقد التقسيط أولاً من شاشة الأقساط قبل تنفيذ المرتجع.',
          );
        }

        // 1. Verify returned quantities against remaining returnable atomically inside tx
        final alreadyReturnedMap = await getAlreadyReturnedQuantities(saleId);
        final saleItems = await getSaleItems(saleId);
        final saleItemsMap = {for (final si in saleItems) si.id: si};

        for (final item in items) {
          final si = saleItemsMap[item.saleItemId];
          if (si != null) {
            final alreadyReturned = alreadyReturnedMap[si.id] ?? alreadyReturnedMap[item.variantId] ?? 0;
            final maxAvailable = si.qty - alreadyReturned;
            if (maxAvailable <= 0 || item.qty > maxAvailable) {
              throw Exception(
                'لا يمكن إرجاع كمية (${item.qty}) تتجاوز الكمية المتبقية القابلة للإرجاع ($maxAvailable) للصنف: ${item.productName}',
              );
            }
          }
        }

        totalCostReversed = items.fold<int>(0, (sum, item) {
          final si = saleItemsMap[item.saleItemId];
          final unitCost = si?.costSnapshot ?? 0;
          return sum + (unitCost * item.qty);
        });

        // 2. Insert return record
        await _db.into(_db.returns).insert(ReturnsCompanion.insert(
          id: returnId,
          branchId: branchId,
          saleId: Value(saleId.isEmpty ? null : saleId),
          cashierId: userId,
          reason: reason,
          refundAmount: totalRefund,
          paymentMethod: paymentMethod,
          date: now,
          createdAt: now,
          updatedAt: now,
        ));

        // 2. Insert return_items & applyStockMovement for each returned item
        for (final item in items) {
          final returnItemId = _uuid.v4();
          await _db.into(_db.returnItems).insert(ReturnItemsCompanion.insert(
            id: returnItemId,
            branchId: branchId,
            returnId: returnId,
            saleItemId: Value(item.saleItemId),
            variantId: item.variantId,
            qty: item.qty,
            refundUnitPrice: item.refundUnitPrice,
            createdAt: now,
          ));

          if (onBeforeApplyStock != null) {
            await onBeforeApplyStock!();
          }

          // 3. Restores stock via applyStockMovement with type return_
          int returnIntDelta = item.qty;
          final si = saleItemsMap[item.saleItemId];
          if (si != null) {
            final meterMatch =
                RegExp(r'•\s*([\d.]+)\s*م').firstMatch(si.size) ??
                RegExp(r'([\d.]+)\s*م').allMatches(si.size).lastOrNull;
            if (meterMatch != null) {
              final soldMeters = double.tryParse(meterMatch.group(1)!) ?? 0.0;
              if (soldMeters > 0) {
                final returnedMeters = si.qty > 0
                    ? (soldMeters * (item.qty / si.qty))
                    : soldMeters;
                final decimalStockKey = 'stock_decimal_${item.variantId}';
                final metaRow = await (_db.select(_db.appMeta)
                      ..where((m) => m.key.equals(decimalStockKey)))
                    .getSingleOrNull();
                final v = await (_db.select(_db.productVariants)
                      ..where((pv) => pv.id.equals(item.variantId)))
                    .getSingleOrNull();
                final currentStock = metaRow != null
                    ? (double.tryParse(metaRow.value) ?? (v?.quantity ?? 0).toDouble())
                    : (v?.quantity ?? 0).toDouble();
                final newStock = currentStock + returnedMeters;
                await _db.into(_db.appMeta).insertOnConflictUpdate(
                  AppMetaCompanion.insert(
                    key: decimalStockKey,
                    value: newStock.toStringAsFixed(3),
                    updatedAt: now,
                  ),
                );
                returnIntDelta = newStock.floor() - (v?.quantity ?? 0);
              }
            }
          }
          await _inventory.applyStockMovement(
            variantId: item.variantId,
            qtyDelta: returnIntDelta,
            type: StockMovementType.return_,
            reason: reason,
            userId: userId,
            refType: 'return',
            refId: returnId,
          );

          final siImei = si?.imei?.trim();
          if (siImei != null && siImei.isNotEmpty) {
            await (_db.update(_db.deviceSerialUnits)
                  ..where(
                    (t) => t.imei.equals(siImei) & t.deletedAt.isNull(),
                  ))
                .write(
              DeviceSerialUnitsCompanion(
                status: const Value('in_stock'),
                saleId: const Value(null),
                updatedAt: Value(now),
              ),
            );
          }
        }

        // 4. Update sale status to 'returned' or 'partially_returned'
        if (saleId.isNotEmpty) {
          if (saleItems.isNotEmpty) {
            final totalSoldQty = saleItems.fold<int>(0, (sum, si) => sum + si.qty);
            int totalReturnedQty = 0;
            for (final si in saleItems) {
              final prevReturned = alreadyReturnedMap[si.id] ?? alreadyReturnedMap[si.variantId] ?? 0;
              final newlyReturned = items
                  .where((it) => (it.saleItemId == si.id) || (it.saleItemId == null && it.variantId == si.variantId))
                  .fold<int>(0, (sum, it) => sum + it.qty);
              totalReturnedQty += (prevReturned + newlyReturned);
            }

            final newStatus = totalReturnedQty >= totalSoldQty ? 'returned' : 'partially_returned';
            await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
              SalesCompanion(
                status: Value(newStatus),
                updatedAt: Value(now),
              ),
            );
          } else {
            await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
              SalesCompanion(
                status: const Value('returned'),
                updatedAt: Value(now),
              ),
            );
          }
        }

        // 5. Record cash movement for refund with current active shiftId (Clarification 2)
        final activeShift = await (_db.select(_db.shifts)
              ..where((s) => s.closedAt.isNull() & s.deletedAt.isNull())
              ..orderBy([(s) => OrderingTerm.desc(s.openedAt)])
              ..limit(1))
            .getSingleOrNull();

        final nowSec = now.millisecondsSinceEpoch ~/ 1000;
        final mMethod = paymentMethod.toLowerCase() == 'card'
            ? 'card'
            : (paymentMethod.toLowerCase() == 'transfer' ? 'transfer' : 'cash');

        // Calculate remaining refundable caps per original payment method
        final salePaymentsList = saleId.isNotEmpty
            ? await (_db.select(_db.salePayments)
                  ..where((sp) => sp.saleId.equals(saleId) & sp.deletedAt.isNull())
                  ..orderBy([(sp) => OrderingTerm.desc(sp.amountPiasters)]))
                .get()
            : <SalePayment>[];

        final remainingCapByMethod = <String, int>{};
        if (salePaymentsList.isNotEmpty) {
          for (final sp in salePaymentsList) {
            final m = sp.method.toLowerCase();
            remainingCapByMethod[m] =
                (remainingCapByMethod[m] ?? 0) + sp.amountPiasters;
          }
          // Subtract prior refunds for the same sale
          final priorReturns = await (_db.select(_db.returns)
                ..where((r) => r.saleId.equals(saleId) & r.deletedAt.isNull()))
              .get();
          final priorReturnIds =
              priorReturns.map((r) => r.id).where((id) => id != returnId).toList();
          if (priorReturnIds.isNotEmpty) {
            final priorRefundMovements = await (_db.select(_db.cashMovements)
                  ..where(
                    (cm) =>
                        cm.referenceId.isIn(priorReturnIds) &
                        cm.type.equals('refund') &
                        cm.deletedAt.isNull(),
                  ))
                .get();
            for (final cm in priorRefundMovements) {
              final m = cm.method.toLowerCase();
              if (remainingCapByMethod.containsKey(m)) {
                final left = remainingCapByMethod[m]! - cm.amountPiasters;
                remainingCapByMethod[m] = left < 0 ? 0 : left;
              }
            }
          }
        }

        if (refunds != null && refunds.isNotEmpty) {
          for (final ref in refunds) {
            final refMethod = ref.method.toLowerCase();
            if (salePaymentsList.isNotEmpty && refMethod != 'cash') {
              final cap = remainingCapByMethod[refMethod] ?? 0;
              if (ref.amountPiasters > cap) {
                throw Exception(
                  'لا يمكن رد مبلغ (${ref.amountPiasters}) عبر $refMethod يتجاوز المتاح من المدفوع أصلاً بهذه الطريقة ($cap)',
                );
              }
              remainingCapByMethod[refMethod] = cap - ref.amountPiasters;
            }
            refundDistribution.add({
              'method': ref.method,
              'amountPiasters': ref.amountPiasters,
            });
            await _db.into(_db.cashMovements).insert(
                  CashMovementsCompanion.insert(
                    id: _uuid.v4(),
                    branchId: branchId,
                    shiftId: Value(activeShift?.id),
                    type: 'refund',
                    method: ref.method,
                    direction: 'out',
                    amountPiasters: ref.amountPiasters,
                    referenceId: Value(returnId),
                    notes: Value(
                      isManagerOverride
                          ? 'مرتجع مبيعات (تجاوز مدير - ${ref.method}): $reason'
                          : 'مرتجع مبيعات (${ref.method}): $reason',
                    ),
                    createdAt: nowSec,
                    updatedAt: nowSec,
                  ),
                );
          }
        } else {
          if (salePaymentsList.isNotEmpty) {
            int remainingRefund = totalRefund;
            for (final sp in salePaymentsList) {
              if (remainingRefund <= 0) break;
              final m = sp.method.toLowerCase();
              final methodCap = remainingCapByMethod[m] ?? 0;
              if (methodCap <= 0) continue;
              final refundForThisPayment =
                  remainingRefund > methodCap ? methodCap : remainingRefund;
              remainingRefund -= refundForThisPayment;
              remainingCapByMethod[m] = methodCap - refundForThisPayment;

              refundDistribution.add({
                'method': sp.method,
                'amountPiasters': refundForThisPayment,
              });
              await _db.into(_db.cashMovements).insert(
                    CashMovementsCompanion.insert(
                      id: _uuid.v4(),
                      branchId: branchId,
                      shiftId: Value(activeShift?.id),
                      type: 'refund',
                      method: sp.method,
                      direction: 'out',
                      amountPiasters: refundForThisPayment,
                      referenceId: Value(returnId),
                      notes: Value('مرتجع مبيعات (${sp.method}): $reason'),
                      createdAt: nowSec,
                      updatedAt: nowSec,
                    ),
                  );
            }
            if (remainingRefund > 0 && paymentMethod.toLowerCase() != 'credit') {
              // Any excess over non-cash splits falls back to cash (never exceeds non-cash caps)
              refundDistribution.add({
                'method': 'cash',
                'amountPiasters': remainingRefund,
              });
              await _db.into(_db.cashMovements).insert(
                    CashMovementsCompanion.insert(
                      id: _uuid.v4(),
                      branchId: branchId,
                      shiftId: Value(activeShift?.id),
                      type: 'refund',
                      method: 'cash',
                      direction: 'out',
                      amountPiasters: remainingRefund,
                      referenceId: Value(returnId),
                      notes: Value('مرتجع مبيعات (نقدي): $reason'),
                      createdAt: nowSec,
                      updatedAt: nowSec,
                    ),
                  );
            }
          } else if (paymentMethod.toLowerCase() != 'credit') {
            refundDistribution.add({
              'method': mMethod,
              'amountPiasters': totalRefund,
            });
            await _db.into(_db.cashMovements).insert(
                  CashMovementsCompanion.insert(
                    id: _uuid.v4(),
                    branchId: branchId,
                    shiftId: Value(activeShift?.id),
                    type: 'refund',
                    method: mMethod,
                    direction: 'out',
                    amountPiasters: totalRefund,
                    referenceId: Value(returnId),
                    notes: Value('مرتجع مبيعات ($mMethod): $reason'),
                    createdAt: nowSec,
                    updatedAt: nowSec,
                  ),
                );
          }
        }
      },
      branchId: branchId,
      entity: 'return',
      entityId: returnId,
      operation: 'insert',
      userId: userId,
      auditAction: isManagerOverride ? 'manager_refund_override' : 'return',
      resolvePayload: () => jsonEncode({
        if (isManagerOverride) 'managerOverride': true,
        'reason': reason,
        'costReversedPiasters': totalCostReversed,
        'refundDistribution': refundDistribution,
      }),
    );
  }

  @override
  Future<List<Sale>> getRecentSales({int limit = 20}) async {
    return (_db.select(_db.sales)
          ..where((s) => s.deletedAt.isNull() & s.status.isNotIn(['returned', 'cancelled']))
          ..orderBy([(s) => OrderingTerm.desc(s.date)])
          ..limit(limit))
        .get();
  }

  @override
  Future<List<ReturnableSaleRow>> searchReturnableSales({
    String? query,
    int limit = 30,
  }) async {
    final clean = (query ?? '').trim().replaceFirst(RegExp(r'^#'), '').trim();

    final joinQuery = _db.select(_db.sales).join([
      leftOuterJoin(
        _db.customers,
        _db.customers.id.equalsExp(_db.sales.customerId),
      ),
    ])
      ..where(
        _db.sales.deletedAt.isNull() &
            _db.sales.status.isNotIn(const ['returned', 'cancelled']),
      )
      ..orderBy([OrderingTerm.desc(_db.sales.date)]);

    if (clean.isNotEmpty) {
      final numVal = double.tryParse(clean.replaceAll(',', ''));
      Expression<bool> predicate = _db.sales.id.contains(clean) |
          _db.sales.shortRef.contains(clean) |
          _db.customers.name.contains(clean) |
          _db.customers.phone.contains(clean);
      if (numVal != null) {
        final piasters = (numVal * 100).round();
        predicate = predicate | _db.sales.total.equals(piasters);
        final intVal = int.tryParse(clean);
        if (intVal != null && intVal != piasters) {
          predicate = predicate | _db.sales.total.equals(intVal);
        }
      }
      joinQuery.where(predicate);
    }

    joinQuery.limit(limit);
    final rows = await joinQuery.get();
    return rows.map((row) {
      final sale = row.readTable(_db.sales);
      final cust = row.readTableOrNull(_db.customers);
      return ReturnableSaleRow(
        sale: sale,
        customerName: cust?.name,
        customerPhone: cust?.phone,
      );
    }).toList();
  }

  @override
  Future<List<SaleItem>> getSaleItems(String saleId) async {
    return (_db.select(_db.saleItems)..where((si) => si.saleId.equals(saleId))).get();
  }

  @override
  Future<Sale?> getSaleByIdOrRef(String query) async {
    final clean = query.trim().replaceFirst(RegExp(r'^#'), '').trim();
    return (_db.select(_db.sales)
          ..where((s) => (s.id.equals(clean) | s.shortRef.equals(clean)) & s.deletedAt.isNull()))
        .getSingleOrNull();
  }

  @override
  Future<List<ReturnEntity>> getReturnsHistory({int limit = 50}) async {
    final query = _db.select(_db.returns).join([
      leftOuterJoin(_db.sales, _db.sales.id.equalsExp(_db.returns.saleId)),
      leftOuterJoin(_db.customers, _db.customers.id.equalsExp(_db.sales.customerId)),
      leftOuterJoin(_db.users, _db.users.id.equalsExp(_db.returns.cashierId)),
    ])..where(_db.returns.deletedAt.isNull())
      ..orderBy([OrderingTerm.desc(_db.returns.date)])
      ..limit(limit);

    final rows = await query.get();
    if (rows.isEmpty) return [];

    final returnIds = rows.map((r) => r.readTable(_db.returns).id).toList();

    final itemRows = await (_db.select(_db.returnItems)
          ..where((i) => i.returnId.isIn(returnIds)))
        .get();

    final variantIds = itemRows.map((i) => i.variantId).toSet().toList();
    final Map<String, ({String name, String color, String size})> variantInfoMap = {};
    if (variantIds.isNotEmpty) {
      final variantsWithProducts = await (_db.select(_db.productVariants).join([
        innerJoin(_db.products, _db.products.id.equalsExp(_db.productVariants.productId)),
      ])..where(_db.productVariants.id.isIn(variantIds))).get();

      for (final vwp in variantsWithProducts) {
        final v = vwp.readTable(_db.productVariants);
        final p = vwp.readTable(_db.products);
        variantInfoMap[v.id] = (name: p.name, color: v.color, size: v.size);
      }
    }

    final Map<String, List<ReturnItemEntity>> itemsByReturnId = {};
    for (final item in itemRows) {
      final info = variantInfoMap[item.variantId];
      final list = itemsByReturnId.putIfAbsent(item.returnId, () => []);
      list.add(ReturnItemEntity(
        id: item.id,
        saleItemId: item.saleItemId ?? '',
        variantId: item.variantId,
        productName: info?.name ?? '',
        color: info?.color ?? '',
        size: info?.size ?? '',
        maxQty: item.qty,
        qty: item.qty,
        refundUnitPrice: item.refundUnitPrice,
      ));
    }

    return rows.map((row) {
      final r = row.readTable(_db.returns);
      final s = row.readTableOrNull(_db.sales);
      final c = row.readTableOrNull(_db.customers);
      final u = row.readTableOrNull(_db.users);

      return ReturnEntity(
        id: r.id,
        saleId: r.saleId,
        saleShortRef: s?.shortRef,
        customerName: c?.name,
        customerPhone: c?.phone,
        cashierId: r.cashierId,
        cashierName: u?.displayName ?? r.cashierId,
        reason: r.reason,
        refundAmount: r.refundAmount,
        paymentMethod: r.paymentMethod,
        date: r.date,
        items: itemsByReturnId[r.id] ?? [],
      );
    }).toList();
  }
}
