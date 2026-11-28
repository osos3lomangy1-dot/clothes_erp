import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../database/app_database.dart';
import 'license_crypto_codec.dart';
import 'trial_anchor_storage.dart';

export 'license_crypto_codec.dart';
export 'trial_anchor_storage.dart';

enum LicenseState {
  trialActive,
  trialExpired,
  licensedLifetime,
  licensedExpiring,
  clockTampered,
}

class LicenseInfo {
  final LicenseState state;
  final String machineId;
  final int daysRemaining;
  final String? licenseKey;
  final String licenseType; // 'trial', 'lifetime', 'annual', 'trial_extension'
  final String tier; // 'basic', 'pro', 'enterprise'
  final DateTime? expiryDate;
  final DateTime? firstInstalledAt;
  final bool isActivated;
  final String statusMessage;

  const LicenseInfo({
    required this.state,
    required this.machineId,
    required this.daysRemaining,
    this.licenseKey,
    required this.licenseType,
    required this.tier,
    this.expiryDate,
    this.firstInstalledAt,
    required this.isActivated,
    required this.statusMessage,
  });

  bool get isValid =>
      state == LicenseState.trialActive ||
      state == LicenseState.licensedLifetime ||
      state == LicenseState.licensedExpiring;
}

class LicenseActivationService {
  static const String secretKey = LicenseCryptoCodec.secretKey;
  static const int defaultTrialDays = 14;

  final AppDatabase _db;
  final TrialAnchorStorage _anchorStorage;
  final _statusController = StreamController<LicenseInfo>.broadcast();

  LicenseActivationService(
    this._db, {
    TrialAnchorStorage? anchorStorage,
  }) : _anchorStorage = anchorStorage ?? TrialAnchorStorage();

  Stream<LicenseInfo> get onStatusChanged => _statusController.stream;

  void dispose() {
    _statusController.close();
  }

  /// Generates or retrieves the unique hardware machine identifier.
  /// Formatted as: BAY3AH-XXXX-YYYY-ZZZZ
  Future<String> getMachineId() async {
    final existingRow = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('license.machine_id')))
        .getSingleOrNull();

    if (existingRow != null && existingRow.value.trim().isNotEmpty) {
      final mid = existingRow.value.trim();
      final anchors = await _anchorStorage.readExternalAnchors(machineId: mid);
      final hasSavedMid = anchors.any(
        (a) =>
            a.savedMachineId != null &&
            a.savedMachineId!.trim().toUpperCase() == mid.toUpperCase(),
      );
      if (!hasSavedMid) {
        await _anchorStorage.writeExternalAnchors(
          machineId: mid,
          savedMachineId: mid,
        );
      }
      return mid;
    }

    // Try recovering machineId from external signed anchors before generating a new one
    final externalAnchors = await _anchorStorage.readExternalAnchors();
    for (final anchor in externalAnchors) {
      final recoveredMid =
          (anchor.savedMachineId != null && anchor.savedMachineId!.trim().isNotEmpty)
              ? anchor.savedMachineId!.trim().toUpperCase()
              : anchor.machineId.trim().toUpperCase();
      if (recoveredMid.isNotEmpty) {
        await _db.into(_db.appMeta).insert(
              AppMetaCompanion.insert(
                key: 'license.machine_id',
                value: recoveredMid,
                updatedAt: DateTime.now(),
              ),
              mode: InsertMode.insertOrReplace,
            );
        return recoveredMid;
      }
    }

    // Derive deterministic hardware fingerprint
    var raw = '${Platform.operatingSystem}_${Platform.environment['COMPUTERNAME'] ?? 'LOCAL'}_'
        '${Platform.environment['PROCESSOR_IDENTIFIER'] ?? 'CPU'}_'
        '${Platform.environment['PROCESSOR_REVISION'] ?? 'REV'}';

    if (Platform.isWindows) {
      try {
        final result = Process.runSync(
          'reg',
          ['query', r'HKLM\SOFTWARE\Microsoft\Cryptography', '/v', 'MachineGuid'],
          runInShell: true,
        );
        if (result.exitCode == 0 && result.stdout != null) {
          final match = RegExp(r'MachineGuid\s+REG_SZ\s+([a-zA-Z0-9\-]+)')
              .firstMatch(result.stdout.toString());
          if (match != null) {
            raw += '_${match.group(1)}';
          }
        }
      } catch (_) {}
    }

    final hashBytes = sha256.convert(utf8.encode(raw)).bytes;
    final hexStr = hashBytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();

    final machineId = 'BAY3AH-${hexStr.substring(0, 4)}-${hexStr.substring(4, 8)}-${hexStr.substring(8, 12)}';

    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.machine_id',
            value: machineId,
            updatedAt: DateTime.now(),
          ),
          mode: InsertMode.insertOrReplace,
        );
    await _anchorStorage.writeExternalAnchors(
      machineId: machineId,
      savedMachineId: machineId,
    );

    return machineId;
  }

  /// Checks the current license and trial lifecycle, including anti-clock rollback detection.
  Future<LicenseInfo> checkLicenseStatus() async {
    final machineId = await getMachineId();
    final now = DateTime.now();

    // Read DB + external signed anchors (Windows Registry + %LOCALAPPDATA% backup)
    final lastSeenRow = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('license.last_seen_date')))
        .getSingleOrNull();
    final trialStartRow = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('license.trial_start')))
        .getSingleOrNull();

    final dbLastSeen =
        lastSeenRow != null ? DateTime.tryParse(lastSeenRow.value) : null;
    final dbTrialStart =
        trialStartRow != null ? DateTime.tryParse(trialStartRow.value) : null;

    final externalAnchors = await _anchorStorage.readExternalAnchors(
      machineId: machineId,
    );

    final allLastSeen = <DateTime>[
      ?dbLastSeen,
      ...externalAnchors.map((a) => a.lastSeenDate).whereType<DateTime>(),
    ];
    DateTime? latestLastSeen;
    for (final dt in allLastSeen) {
      if (latestLastSeen == null || dt.isAfter(latestLastSeen)) {
        latestLastSeen = dt;
      }
    }

    // 1. Anti-Clock Rollback Detection across all 3 sources
    if (latestLastSeen != null &&
        now.isBefore(latestLastSeen.subtract(const Duration(minutes: 5)))) {
      final info = LicenseInfo(
        state: LicenseState.clockTampered,
        machineId: machineId,
        daysRemaining: 0,
        licenseType: 'none',
        tier: 'none',
        isActivated: false,
        statusMessage:
            'تم اكتشاف تلاعب في ساعة النظام. يرجى ضبط توقيت ويندوز أو إدخال كود التفعيل.',
      );
      _statusController.add(info);
      return info;
    }

    // Resolve oldest valid trial_start across all 3 sources (or initialize to now)
    final allTrialStarts = <DateTime>[
      ?dbTrialStart,
      ...externalAnchors.map((a) => a.trialStart).whereType<DateTime>(),
    ];
    DateTime trialStart = now;
    if (allTrialStarts.isNotEmpty) {
      trialStart = allTrialStarts.first;
      for (final dt in allTrialStarts.skip(1)) {
        if (dt.isBefore(trialStart)) {
          trialStart = dt;
        }
      }
    }

    final effectiveLastSeen =
        (latestLastSeen != null && latestLastSeen.isAfter(now))
            ? latestLastSeen
            : now;

    // Synchronize trial_start and last_seen_date to all 3 sources
    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.last_seen_date',
            value: effectiveLastSeen.toIso8601String(),
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );
    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.trial_start',
            value: trialStart.toIso8601String(),
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );
    await _anchorStorage.writeExternalAnchors(
      machineId: machineId,
      trialStart: trialStart,
      lastSeenDate: effectiveLastSeen,
    );

    // 2. Check for active license key (in appMeta, or auto-recover from external anchors)
    final statusRow = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('license.status')))
        .getSingleOrNull();
    final keyRow = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals('license.key')))
        .getSingleOrNull();

    String? activeKey;
    if (statusRow?.value == 'active' &&
        keyRow != null &&
        keyRow.value.trim().isNotEmpty) {
      activeKey = keyRow.value.trim();
    } else {
      for (final anchor in externalAnchors) {
        final candidate = anchor.licenseKey?.trim();
        if (candidate != null && candidate.isNotEmpty) {
          final verified = verifyKey(candidate, expectedMachineId: machineId);
          if (verified != null) {
            activeKey = candidate;
            await _persistActivatedLicenseToDb(
              cleanKey: candidate,
              verification: verified,
              now: now,
            );
            break;
          }
        }
      }
    }

    if (activeKey != null) {
      final verification = verifyKey(activeKey, expectedMachineId: machineId);

      if (verification != null) {
        final isLifetime =
            verification.type == 'lifetime' || verification.expiryDate == null;
        if (isLifetime) {
          final info = LicenseInfo(
            state: LicenseState.licensedLifetime,
            machineId: machineId,
            daysRemaining: 9999,
            licenseKey: activeKey,
            licenseType: 'lifetime',
            tier: verification.tier,
            isActivated: true,
            statusMessage: 'نسخة مرخصة ومدفوعة رسمياً مدى الحياة',
          );
          _statusController.add(info);
          return info;
        } else {
          final exp = verification.expiryDate!;
          final remaining = exp.difference(now).inDays;
          if (now.isBefore(exp)) {
            final info = LicenseInfo(
              state: LicenseState.licensedExpiring,
              machineId: machineId,
              daysRemaining: remaining,
              licenseKey: activeKey,
              licenseType: verification.type,
              tier: verification.tier,
              expiryDate: exp,
              isActivated: true,
              statusMessage: 'نسخة مرخصة رسمياً (متبقي $remaining يوم)',
            );
            _statusController.add(info);
            return info;
          }
        }
      }
    }

    // 3. Fallback: Free Trial Lifecycle (14 days)
    final trialEnd = trialStart.add(const Duration(days: defaultTrialDays));
    final remainingDays = trialEnd.difference(now).inDays;

    if (now.isBefore(trialEnd) && remainingDays >= 0) {
      final info = LicenseInfo(
        state: LicenseState.trialActive,
        machineId: machineId,
        daysRemaining: remainingDays,
        licenseType: 'trial',
        tier: 'enterprise',
        firstInstalledAt: trialStart,
        expiryDate: trialEnd,
        isActivated: false,
        statusMessage: 'النسخة التجريبية المجانية - متبقي $remainingDays يوم',
      );
      _statusController.add(info);
      return info;
    } else {
      final info = LicenseInfo(
        state: LicenseState.trialExpired,
        machineId: machineId,
        daysRemaining: 0,
        licenseType: 'trial',
        tier: 'enterprise',
        firstInstalledAt: trialStart,
        expiryDate: trialEnd,
        isActivated: false,
        statusMessage: 'انتهت الفترة التجريبية للنظام. يرجى إدخال كود التفعيل المرخص للمتابعة.',
      );
      _statusController.add(info);
      return info;
    }
  }

  /// Verifies and activates a license key for this machine.
  Future<LicenseInfo> activateLicense(String licenseKey) async {
    final cleanKey = licenseKey.trim();
    if (cleanKey.isEmpty) {
      throw Exception('يرجى إدخال كود التفعيل.');
    }

    final machineId = await getMachineId();
    final verification = verifyKey(cleanKey, expectedMachineId: machineId);

    if (verification == null) {
      throw Exception('كود التفعيل غير صالح، أو مخصص لجهاز آخر، أو تم التلاعب به.');
    }

    final now = DateTime.now();
    if (verification.expiryDate != null && now.isAfter(verification.expiryDate!)) {
      throw Exception('كود التفعيل منتهي الصلاحية.');
    }

    // Persist activated license in appMeta and external anchors
    await _persistActivatedLicenseToDb(
      cleanKey: cleanKey,
      verification: verification,
      now: now,
    );
    await _anchorStorage.writeExternalAnchors(
      machineId: machineId,
      licenseKey: cleanKey,
      savedMachineId: machineId,
    );

    return await checkLicenseStatus();
  }

  Future<void> _persistActivatedLicenseToDb({
    required String cleanKey,
    required DecodedLicensePayload verification,
    required DateTime now,
  }) async {
    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.status',
            value: 'active',
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );

    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.key',
            value: cleanKey,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );

    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.type',
            value: verification.type,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );

    await _db.into(_db.appMeta).insert(
          AppMetaCompanion.insert(
            key: 'license.tier',
            value: verification.tier,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );

    if (verification.expiryDate != null) {
      await _db.into(_db.appMeta).insert(
            AppMetaCompanion.insert(
              key: 'license.expiry',
              value: verification.expiryDate!.toIso8601String(),
              updatedAt: now,
            ),
            mode: InsertMode.insertOrReplace,
          );
    }
  }

  /// Cryptographic offline key verification.
  static DecodedLicensePayload? verifyKey(
    String key, {
    String? expectedMachineId,
  }) {
    return LicenseCryptoCodec.verifyKey(key, expectedMachineId: expectedMachineId);
  }

  /// Generates a signed cryptographic license key for a specific Machine ID.
  static String generateKey({
    required String machineId,
    required String type,
    required String tier,
    DateTime? expiryDate,
  }) {
    return LicenseCryptoCodec.generateKey(
      machineId: machineId,
      type: type,
      tier: tier,
      expiryDate: expiryDate,
    );
  }

  /// Generates the daily rescue challenge for this machine.
  Future<String> getRescueChallenge([DateTime? date]) async {
    final mid = await getMachineId();
    return LicenseCryptoCodec.generateRescueChallenge(mid, date);
  }

  /// Verifies the entered Master Rescue PIN against this machine's daily challenge.
  Future<bool> verifyRescuePin(String enteredPin, [DateTime? date]) async {
    final challenge = await getRescueChallenge(date);
    return LicenseCryptoCodec.verifyMasterRescuePin(challenge, enteredPin);
  }

  /// Resets the master admin's password after verifying the rescue PIN.
  Future<void> resetAdminPassword({
    required String newPassword,
    required String rescuePin,
    DateTime? date,
  }) async {
    final isValid = await verifyRescuePin(rescuePin, date);
    if (!isValid) {
      throw Exception('رمز الإنقاذ غير صحيح أو منتهي الصلاحية.');
    }

    final cleanPass = newPassword.trim();
    if (cleanPass.length < 4) {
      throw Exception('كلمة المرور الجديدة يجب ألا تقل عن 4 محارف.');
    }

    final now = DateTime.now();
    final adminRow = await (_db.select(_db.users)
          ..where((u) => u.role.equals('admin') & u.deletedAt.isNull()))
        .getSingleOrNull();

    if (adminRow != null) {
      await (_db.update(_db.users)..where((u) => u.id.equals(adminRow.id))).write(
        UsersCompanion(
          passwordHash: Value('hash_$cleanPass'),
          updatedAt: Value(now),
        ),
      );
    } else {
      await _db.into(_db.users).insert(
        UsersCompanion.insert(
          id: 'admin_master',
          branchId: 'branch-1',
          username: 'admin',
          displayName: 'المدير العام',
          role: 'admin',
          passwordHash: 'hash_$cleanPass',
          passwordSalt: 'salt',
          isActive: const Value(true),
          createdAt: now,
          updatedAt: now,
        ),
        mode: InsertMode.insertOrReplace,
      );
    }
  }
}
