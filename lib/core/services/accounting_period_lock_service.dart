import '../../features/installments/data/services/manager_pin_service.dart';
import '../database/app_database.dart';

class AccountingPeriodLockedException implements Exception {
  final String message;
  const AccountingPeriodLockedException(this.message);

  @override
  String toString() => message;
}

class AccountingPeriodLockService {
  static const String metaKey = 'accounting.period_lock_until';

  final AppDatabase _db;
  final ManagerPinService? _pinService;

  AccountingPeriodLockService(this._db, [this._pinService]);

  Future<DateTime?> getLockUntilDate() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(metaKey)))
        .getSingleOrNull();
    if (row == null) return null;
    final raw = row.value.trim();
    if (raw.isEmpty) return null;
    final parts = raw.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  Future<void> setLockUntilDate({
    required DateTime? lockUntil,
    required String pin,
  }) async {
    if (_pinService != null && await _pinService.isPinRequired()) {
      final res = await _pinService.verifyPin(
        pin: pin,
        operation: 'accounting_period_lock',
      );
      if (!res.ok) {
        throw Exception(res.error ?? 'فشل التحقق من الرقم السري للمدير');
      }
    }

    if (lockUntil == null) {
      await (_db.delete(_db.appMeta)..where((t) => t.key.equals(metaKey))).go();
      return;
    }

    final formatted =
        '${lockUntil.year.toString().padLeft(4, '0')}-${lockUntil.month.toString().padLeft(2, '0')}-${lockUntil.day.toString().padLeft(2, '0')}';
    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: metaKey,
            value: formatted,
            updatedAt: DateTime.now(),
          ),
        );
  }

  Future<void> assertUnlocked(
    DateTime targetDate, {
    String actionLabel = 'تنفيذ العملية',
  }) async {
    final lockUntil = await getLockUntilDate();
    if (lockUntil == null) return;
    final targetDay = DateTime(targetDate.year, targetDate.month, targetDate.day);
    final lockDay = DateTime(lockUntil.year, lockUntil.month, lockUntil.day);
    if (!targetDay.isAfter(lockDay)) {
      final formatted =
          '${lockDay.year}/${lockDay.month.toString().padLeft(2, '0')}/${lockDay.day.toString().padLeft(2, '0')}';
      throw AccountingPeriodLockedException(
        'الفترة المحاسبية مغلقة حتى تاريخ $formatted — لا يمكن $actionLabel داخل الفترة المغلقة',
      );
    }
  }
}

