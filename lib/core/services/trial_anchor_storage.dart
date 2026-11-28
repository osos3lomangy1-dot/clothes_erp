import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'license_crypto_codec.dart';

typedef TrialAnchorPayload = TrialAnchorData;

/// Signed trial & anti-tamper anchor payload stored outside the database.
class TrialAnchorData {
  final String machineId;
  final DateTime? trialStart;
  final DateTime? lastSeenDate;
  final String? licenseKey;
  final String? savedMachineId;

  const TrialAnchorData({
    required this.machineId,
    this.trialStart,
    this.lastSeenDate,
    this.licenseKey,
    this.savedMachineId,
  });
}

/// Manages HMAC-SHA256 signed trial anchors in external system locations:
/// 1) Windows Registry under `HKCU\Software\Bay3ahERP` (user-level, no admin needed)
/// 2) Local system backup file `%LOCALAPPDATA%\Bay3ahSystem\.trial_anchor.json`
class TrialAnchorStorage {
  static const String registryKeyPath = r'HKCU\Software\Bay3ahERP';
  static const String registryValueName = 'TrialAnchor';

  final bool enabled;
  final String? customFilePath;
  final String? Function()? _readRegistryOverride;
  final void Function(String value)? _writeRegistryOverride;
  final String? Function()? _readFileOverride;
  final void Function(String value)? _writeFileOverride;

  TrialAnchorStorage({
    bool? enabled,
    this.customFilePath,
    String? Function()? readRegistry,
    void Function(String value)? writeRegistry,
    String? Function()? readFile,
    void Function(String value)? writeFile,
  })  : enabled = enabled ?? !Platform.environment.containsKey('FLUTTER_TEST'),
        _readRegistryOverride = readRegistry,
        _writeRegistryOverride = writeRegistry,
        _readFileOverride = readFile,
        _writeFileOverride = writeFile;

  /// Signs [trialStart], [lastSeenDate], [licenseKey], and [savedMachineId]
  /// bound to [machineId] and [LicenseCryptoCodec.secretKey] using HMAC-SHA256.
  static String signPayload({
    required String machineId,
    DateTime? trialStart,
    DateTime? lastSeenDate,
    String? licenseKey,
    String? savedMachineId,
  }) {
    final normMid = machineId.trim().toUpperCase();
    final trialIso = trialStart?.toIso8601String();
    final lastSeenIso = lastSeenDate?.toIso8601String();
    final cleanKey = licenseKey?.trim();
    final effectiveLicenseKey =
        (cleanKey != null && cleanKey.isNotEmpty) ? cleanKey : null;
    final cleanSavedMid = savedMachineId?.trim().toUpperCase();
    final effectiveSavedMid =
        (cleanSavedMid != null && cleanSavedMid.isNotEmpty)
            ? cleanSavedMid
            : null;
    final sig = _computeHmac(
      machineId: normMid,
      trialStartIso: trialIso,
      lastSeenIso: lastSeenIso,
      licenseKey: effectiveLicenseKey,
      savedMachineId: effectiveSavedMid,
    );

    return jsonEncode({
      'v': 1,
      'mid': normMid,
      'trial_start': ?trialIso,
      'last_seen_date': ?lastSeenIso,
      'license_key': ?effectiveLicenseKey,
      'saved_machine_id': ?effectiveSavedMid,
      'sig': sig,
    });
  }

  /// Verifies and decodes a signed JSON anchor string.
  /// Returns `null` if malformed, tampered, or bound to another [expectedMachineId].
  static TrialAnchorData? verifyPayload(
    String rawJson, {
    String? expectedMachineId,
  }) {
    try {
      final decoded = jsonDecode(rawJson.trim());
      if (decoded is! Map<String, dynamic>) return null;

      final mid = (decoded['mid'] as String? ?? '').trim().toUpperCase();
      final sig = (decoded['sig'] as String? ?? '').trim().toLowerCase();
      if (mid.isEmpty || sig.isEmpty) return null;

      if (expectedMachineId != null &&
          mid != expectedMachineId.trim().toUpperCase()) {
        return null;
      }

      final trialIso = decoded['trial_start'] as String?;
      final lastSeenIso = decoded['last_seen_date'] as String?;
      final licenseKey = decoded['license_key'] as String?;
      final savedMachineId = decoded['saved_machine_id'] as String?;

      final expectedSig = _computeHmac(
        machineId: mid,
        trialStartIso: trialIso,
        lastSeenIso: lastSeenIso,
        licenseKey: licenseKey,
        savedMachineId: savedMachineId,
      );
      if (sig != expectedSig) {
        return null;
      }

      final trialStart =
          trialIso != null ? DateTime.tryParse(trialIso) : null;
      final lastSeenDate =
          lastSeenIso != null ? DateTime.tryParse(lastSeenIso) : null;

      if (trialIso != null && trialStart == null) return null;
      if (lastSeenIso != null && lastSeenDate == null) return null;

      return TrialAnchorData(
        machineId: mid,
        trialStart: trialStart,
        lastSeenDate: lastSeenDate,
        licenseKey: licenseKey,
        savedMachineId: savedMachineId,
      );
    } catch (_) {
      return null;
    }
  }

  static String _computeHmac({
    required String machineId,
    String? trialStartIso,
    String? lastSeenIso,
    String? licenseKey,
    String? savedMachineId,
  }) {
    final canonical =
        '$machineId|${trialStartIso ?? ''}|${lastSeenIso ?? ''}|${licenseKey ?? ''}|${savedMachineId ?? ''}';
    final hmac = Hmac(sha256, utf8.encode(LicenseCryptoCodec.secretKey));
    return hmac.convert(utf8.encode(canonical)).toString().toLowerCase();
  }

  /// Reads valid signed anchors from Registry and local backup file.
  Future<List<TrialAnchorData>> readExternalAnchors({
    String? machineId,
  }) async {
    if (!enabled) return const [];
    final results = <TrialAnchorData>[];

    final regRaw = _readFromRegistry();
    if (regRaw != null && regRaw.isNotEmpty) {
      final parsed = verifyPayload(regRaw, expectedMachineId: machineId);
      if (parsed != null) results.add(parsed);
    }

    final fileRaw = _readFromBackupFile();
    if (fileRaw != null && fileRaw.isNotEmpty) {
      final parsed = verifyPayload(fileRaw, expectedMachineId: machineId);
      if (parsed != null) results.add(parsed);
    }

    return results;
  }

  /// Writes the signed anchor to both Registry and local backup file,
  /// preserving any existing external fields not overridden in this call.
  Future<void> writeExternalAnchors({
    required String machineId,
    DateTime? trialStart,
    DateTime? lastSeenDate,
    String? licenseKey,
    String? savedMachineId,
  }) async {
    if (!enabled) return;

    final existing = await readExternalAnchors(machineId: machineId);
    DateTime? mergedTrialStart = trialStart;
    DateTime? mergedLastSeen = lastSeenDate;
    String? mergedLicenseKey = licenseKey;
    String? mergedSavedMachineId = savedMachineId;

    for (final anchor in existing) {
      if (mergedTrialStart == null && anchor.trialStart != null) {
        mergedTrialStart = anchor.trialStart;
      }
      if (mergedLastSeen == null && anchor.lastSeenDate != null) {
        mergedLastSeen = anchor.lastSeenDate;
      }
      if ((mergedLicenseKey == null || mergedLicenseKey.isEmpty) &&
          anchor.licenseKey != null &&
          anchor.licenseKey!.isNotEmpty) {
        mergedLicenseKey = anchor.licenseKey;
      }
      if ((mergedSavedMachineId == null || mergedSavedMachineId.isEmpty) &&
          anchor.savedMachineId != null &&
          anchor.savedMachineId!.isNotEmpty) {
        mergedSavedMachineId = anchor.savedMachineId;
      }
    }

    final payload = signPayload(
      machineId: machineId,
      trialStart: mergedTrialStart,
      lastSeenDate: mergedLastSeen,
      licenseKey: mergedLicenseKey,
      savedMachineId: mergedSavedMachineId ?? machineId,
    );
    _writeToRegistry(payload);
    _writeToBackupFile(payload);
  }

  String? _readFromRegistry() {
    if (_readRegistryOverride != null) {
      try {
        return _readRegistryOverride();
      } catch (_) {
        return null;
      }
    }
    if (!Platform.isWindows) return null;
    try {
      final res = Process.runSync(
        'reg',
        ['query', registryKeyPath, '/v', registryValueName],
        runInShell: false,
      );
      if (res.exitCode != 0 || res.stdout == null) return null;
      final match = RegExp(
        r'TrialAnchor\s+REG_SZ\s+(.+)',
      ).firstMatch(res.stdout.toString());
      return match?.group(1)?.trim();
    } catch (_) {
      return null;
    }
  }

  void _writeToRegistry(String payload) {
    if (_writeRegistryOverride != null) {
      try {
        _writeRegistryOverride(payload);
      } catch (_) {}
      return;
    }
    if (!Platform.isWindows) return;
    try {
      Process.runSync(
        'reg',
        [
          'add',
          registryKeyPath,
          '/v',
          registryValueName,
          '/t',
          'REG_SZ',
          '/d',
          payload,
          '/f',
        ],
        runInShell: false,
      );
    } catch (_) {}
  }

  File? _resolveBackupFile() {
    if (customFilePath != null && customFilePath!.trim().isNotEmpty) {
      return File(customFilePath!);
    }
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData == null || localAppData.trim().isEmpty) {
      return null;
    }
    final sep = Platform.pathSeparator;
    return File('$localAppData${sep}Bay3ahSystem$sep.trial_anchor.json');
  }

  String? _readFromBackupFile() {
    if (_readFileOverride != null) {
      try {
        return _readFileOverride();
      } catch (_) {
        return null;
      }
    }
    try {
      final file = _resolveBackupFile();
      if (file == null || !file.existsSync()) return null;
      return file.readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  void _writeToBackupFile(String payload) {
    if (_writeFileOverride != null) {
      try {
        _writeFileOverride(payload);
      } catch (_) {}
      return;
    }
    try {
      final file = _resolveBackupFile();
      if (file == null) return;
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(payload, flush: true);
    } catch (_) {}
  }
}
