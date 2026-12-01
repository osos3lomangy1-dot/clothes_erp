import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('app_db_v11_to_v14_test_');
  });

  tearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test(
    'executes actual AppDatabase migration V11 -> V14 preserving customer, sale, and installment data',
    () async {
      final dbFile = File('${tempDir.path}${Platform.pathSeparator}v11.sqlite');
      final nowSec = DateTime(2026, 10, 1).millisecondsSinceEpoch ~/ 1000;

      // 1. Create real SQLite DB at schema v11 (before v12 device_serial_units/imei,
      //    v13 cash_wallets/wallet_transactions, v14 repair_tickets/repair_ticket_parts)
      final raw = sqlite3.open(dbFile.path);
      try {
        raw.execute('''
          PRAGMA user_version = 11;

          CREATE TABLE customers (
            id TEXT PRIMARY KEY,
            branch_id TEXT NOT NULL,
            name TEXT NOT NULL,
            phone TEXT NOT NULL,
            loyalty_points INTEGER NOT NULL DEFAULT 0,
            discount_percent INTEGER NOT NULL DEFAULT 0,
            customer_type TEXT NOT NULL DEFAULT 'retail',
            credit_limit INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          );

          CREATE TABLE sales (
            id TEXT PRIMARY KEY,
            branch_id TEXT NOT NULL,
            short_ref TEXT NOT NULL,
            customer_id TEXT,
            shift_id TEXT,
            cashier_id TEXT NOT NULL,
            subtotal INTEGER NOT NULL,
            discount_type TEXT NOT NULL,
            discount_value INTEGER NOT NULL DEFAULT 0,
            discount_amount INTEGER NOT NULL DEFAULT 0,
            total INTEGER NOT NULL,
            payment_method TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'completed',
            date INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          );

          CREATE TABLE sale_items (
            id TEXT PRIMARY KEY,
            branch_id TEXT NOT NULL,
            sale_id TEXT NOT NULL,
            variant_id TEXT NOT NULL,
            product_name TEXT NOT NULL,
            color TEXT NOT NULL,
            size TEXT NOT NULL,
            qty INTEGER NOT NULL,
            price_snapshot INTEGER NOT NULL,
            cost_snapshot INTEGER NOT NULL,
            line_discount INTEGER NOT NULL DEFAULT 0,
            promotion_discount_piasters INTEGER NOT NULL DEFAULT 0,
            line_total INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            deleted_at INTEGER
          );

          CREATE TABLE customer_installments (
            id TEXT PRIMARY KEY,
            branch_id TEXT NOT NULL,
            sale_id TEXT NOT NULL,
            customer_id TEXT NOT NULL,
            plan_id TEXT,
            total_piasters INTEGER NOT NULL,
            down_payment_piasters INTEGER NOT NULL DEFAULT 0,
            principal_piasters INTEGER NOT NULL,
            interest_bp INTEGER NOT NULL,
            monthly_amount_piasters INTEGER NOT NULL,
            remaining_piasters INTEGER NOT NULL,
            duration_months INTEGER NOT NULL,
            start_date INTEGER NOT NULL,
            end_date INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'active',
            created_by TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          );

          CREATE TABLE installment_payments (
            id TEXT PRIMARY KEY,
            branch_id TEXT NOT NULL,
            customer_installment_id TEXT NOT NULL,
            amount_piasters INTEGER NOT NULL,
            payment_method TEXT NOT NULL CHECK(payment_method IN ('cash','card')),
            paid_at INTEGER NOT NULL,
            receipt_number TEXT,
            notes TEXT,
            recorded_by TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          );

          CREATE TABLE app_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL,
            updated_at INTEGER NOT NULL
          );
        ''');

        raw.execute(
          '''
          INSERT INTO customers (id, branch_id, name, phone, created_at, updated_at)
          VALUES ('cust-v11', 'default', 'عميل قديم v11', '01012340000', $nowSec, $nowSec);

          INSERT INTO sales (id, branch_id, short_ref, customer_id, cashier_id, subtotal, discount_type, total, payment_method, date, created_at, updated_at)
          VALUES ('sale-v11', 'default', 'INV-V11', 'cust-v11', 'admin-1', 100000, 'none', 100000, 'installment', $nowSec, $nowSec, $nowSec);

          INSERT INTO sale_items (id, branch_id, sale_id, variant_id, product_name, color, size, qty, price_snapshot, cost_snapshot, line_total, created_at)
          VALUES ('si-v11', 'default', 'sale-v11', 'var-1', 'جاكيت v11', 'أسود', 'L', 1, 100000, 60000, 100000, $nowSec);

          INSERT INTO customer_installments (id, branch_id, sale_id, customer_id, total_piasters, down_payment_piasters, principal_piasters, interest_bp, monthly_amount_piasters, remaining_piasters, duration_months, start_date, end_date, status, created_by, created_at, updated_at)
          VALUES ('inst-v11', 'default', 'sale-v11', 'cust-v11', 100000, 20000, 80000, 0, 20000, 80000, 4, $nowSec, ${nowSec + 10368000}, 'active', 'admin-1', $nowSec, $nowSec);
          ''',
        );
      } finally {
        raw.dispose();
      }

      // 2. Open current AppDatabase (v14) to trigger real migration v11 -> v14
      final appDb = AppDatabase(NativeDatabase(dbFile));
      try {
        // Trigger opening & migration
        final versionRow = await appDb
            .customSelect('PRAGMA user_version')
            .getSingle();
        expect(versionRow.data.values.first, 14);

        final integrityRow = await appDb
            .customSelect('PRAGMA integrity_check')
            .getSingle();
        expect(integrityRow.data.values.first, 'ok');

        // Verify legacy v11 data survived intact and is readable via Drift
        final cust = await (appDb.select(appDb.customers)
              ..where((c) => c.id.equals('cust-v11')))
            .getSingle();
        expect(cust.name, 'عميل قديم v11');
        expect(cust.phone, '01012340000');

        final sale = await (appDb.select(appDb.sales)
              ..where((s) => s.id.equals('sale-v11')))
            .getSingle();
        expect(sale.total, 100000);

        final inst = await (appDb.select(appDb.customerInstallments)
              ..where((i) => i.id.equals('inst-v11')))
            .getSingle();
        expect(inst.remainingPiasters, 80000);

        // Verify v12, v13, v14 tables & columns exist and are queryable
        final saleItemCols = await appDb
            .customSelect('PRAGMA table_info("sale_items")')
            .get();
        final colNames =
            saleItemCols.map((r) => (r.data['name'] as String).toLowerCase()).toSet();
        expect(colNames, contains('imei'));
        expect(colNames, contains('device_condition'));

        expect(await appDb.select(appDb.deviceSerialUnits).get(), isEmpty);
        expect(await appDb.select(appDb.cashWallets).get(), isEmpty);
        expect(await appDb.select(appDb.walletTransactions).get(), isEmpty);
        expect(await appDb.select(appDb.repairTickets).get(), isEmpty);
        expect(await appDb.select(appDb.repairTicketParts).get(), isEmpty);
      } finally {
        await appDb.close();
      }
    },
  );
}
