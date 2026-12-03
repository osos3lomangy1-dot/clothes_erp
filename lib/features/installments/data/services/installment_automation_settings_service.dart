import 'dart:convert';

import '../../../../core/database/app_database.dart';
import '../../../../core/di/injection.dart';

enum InstallmentExcessBehavior { last, next }

enum InstallmentUnderpaymentBehavior {
  keepOpen,
  mergeSmallRemainder,
  alwaysMergeToLast,
}

enum InstallmentUnderpaymentDestination { last, next }

enum InstallmentWaiverBehavior { distribute, fromLast }

class InstallmentAutomationSettings {
  final InstallmentExcessBehavior excessBehavior;
  final InstallmentUnderpaymentBehavior underpaymentBehavior;
  final InstallmentUnderpaymentDestination underpaymentDestination;
  final int smallRemainderThresholdPiasters;
  final InstallmentWaiverBehavior waiverBehavior;
  final String defaultListSort;
  final bool autoOpenWhatsAppReceiptAfterPayment;

  const InstallmentAutomationSettings({
    this.excessBehavior = InstallmentExcessBehavior.last,
    this.underpaymentBehavior = InstallmentUnderpaymentBehavior.keepOpen,
    this.underpaymentDestination = InstallmentUnderpaymentDestination.last,
    this.smallRemainderThresholdPiasters = 500,
    this.waiverBehavior = InstallmentWaiverBehavior.distribute,
    this.defaultListSort = 'default',
    this.autoOpenWhatsAppReceiptAfterPayment = false,
  });

  static const Set<String> validListSorts = {
    'default',
    'most_overdue',
    'soonest_due',
    'highest_remaining',
  };

  InstallmentAutomationSettings copyWith({
    InstallmentExcessBehavior? excessBehavior,
    InstallmentUnderpaymentBehavior? underpaymentBehavior,
    InstallmentUnderpaymentDestination? underpaymentDestination,
    int? smallRemainderThresholdPiasters,
    InstallmentWaiverBehavior? waiverBehavior,
    String? defaultListSort,
    bool? autoOpenWhatsAppReceiptAfterPayment,
  }) {
    return InstallmentAutomationSettings(
      excessBehavior: excessBehavior ?? this.excessBehavior,
      underpaymentBehavior: underpaymentBehavior ?? this.underpaymentBehavior,
      underpaymentDestination:
          underpaymentDestination ?? this.underpaymentDestination,
      smallRemainderThresholdPiasters:
          smallRemainderThresholdPiasters ??
          this.smallRemainderThresholdPiasters,
      waiverBehavior: waiverBehavior ?? this.waiverBehavior,
      defaultListSort: defaultListSort ?? this.defaultListSort,
      autoOpenWhatsAppReceiptAfterPayment:
          autoOpenWhatsAppReceiptAfterPayment ??
          this.autoOpenWhatsAppReceiptAfterPayment,
    );
  }

  Map<String, dynamic> toJson() => {
        'excessBehavior': excessBehavior.name,
        'underpaymentBehavior': underpaymentBehavior.name,
        'underpaymentDestination': underpaymentDestination.name,
        'smallRemainderThresholdPiasters': smallRemainderThresholdPiasters,
        'waiverBehavior': waiverBehavior.name,
        'defaultListSort': defaultListSort,
        'autoOpenWhatsAppReceiptAfterPayment':
            autoOpenWhatsAppReceiptAfterPayment,
      };

  factory InstallmentAutomationSettings.fromJson(Map<String, dynamic> json) {
    final excessName = json['excessBehavior'] as String?;
    final underName = json['underpaymentBehavior'] as String?;
    final underDestName = json['underpaymentDestination'] as String?;
    final waiverName = json['waiverBehavior'] as String?;
    final sortName = json['defaultListSort'] as String?;
    final threshold =
        (json['smallRemainderThresholdPiasters'] as num?)?.toInt() ?? 500;

    return InstallmentAutomationSettings(
      excessBehavior: InstallmentExcessBehavior.values.firstWhere(
        (e) => e.name == excessName,
        orElse: () => InstallmentExcessBehavior.last,
      ),
      underpaymentBehavior: InstallmentUnderpaymentBehavior.values.firstWhere(
        (e) => e.name == underName,
        orElse: () => InstallmentUnderpaymentBehavior.keepOpen,
      ),
      underpaymentDestination: InstallmentUnderpaymentDestination.values
          .firstWhere(
            (e) => e.name == underDestName,
            orElse: () => InstallmentUnderpaymentDestination.last,
          ),
      smallRemainderThresholdPiasters: threshold < 0 ? 0 : threshold,
      waiverBehavior: InstallmentWaiverBehavior.values.firstWhere(
        (e) => e.name == waiverName,
        orElse: () => InstallmentWaiverBehavior.distribute,
      ),
      defaultListSort: validListSorts.contains(sortName) ? sortName! : 'default',
      autoOpenWhatsAppReceiptAfterPayment:
          json['autoOpenWhatsAppReceiptAfterPayment'] as bool? ?? false,
    );
  }
}

class InstallmentAutomationSettingsService {
  static const String metaKey = 'installments.automation_settings';

  final AppDatabase _db;
  InstallmentAutomationSettings _cached = const InstallmentAutomationSettings();

  InstallmentAutomationSettingsService(this._db);

  InstallmentAutomationSettings get current => _cached;

  static InstallmentAutomationSettings get currentOrDefault {
    if (getIt.isRegistered<InstallmentAutomationSettingsService>()) {
      return getIt<InstallmentAutomationSettingsService>().current;
    }
    return const InstallmentAutomationSettings();
  }

  Future<InstallmentAutomationSettings> load() async {
    final row = await (_db.select(_db.appMeta)
          ..where((t) => t.key.equals(metaKey)))
        .getSingleOrNull();
    if (row == null || row.value.trim().isEmpty) {
      _cached = const InstallmentAutomationSettings();
      return _cached;
    }
    try {
      final decoded = jsonDecode(row.value) as Map<String, dynamic>;
      _cached = InstallmentAutomationSettings.fromJson(decoded);
    } catch (_) {
      _cached = const InstallmentAutomationSettings();
    }
    return _cached;
  }

  Future<void> save(InstallmentAutomationSettings settings) async {
    _cached = settings;
    await _db.into(_db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: metaKey,
            value: jsonEncode(settings.toJson()),
            updatedAt: DateTime.now(),
          ),
        );
  }
}
