import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:injectable/injectable.dart';

import '../../features/auth/data/datasources/auth_local_data_source.dart';
import '../database/app_database.dart';
import '../database/branch_provider.dart';
import '../database/tx_writer.dart';
import '../errors/failures.dart';

class FeatureDefinition {
  final String key;
  final String label;
  final String description;
  final bool coreAlwaysEnabled;
  final bool defaultEnabled;
  final Set<String> dependencies;

  const FeatureDefinition({
    required this.key,
    required this.label,
    this.description = '',
    required this.coreAlwaysEnabled,
    required this.defaultEnabled,
    this.dependencies = const {},
  });

  String get metaKey => 'feature.$key';
}

class FeatureKeys {
  static const auth = 'auth';
  static const pos = 'pos';
  static const inventory = 'inventory';
  static const inventoryLogs = 'inventoryLogs';
  static const customers = 'customers';
  static const purchases = 'purchases';
  static const suppliers = 'suppliers';
  static const employees = 'employees';
  static const payroll = 'payroll';
  static const shifts = 'shifts';
  static const reports = 'reports';
  static const expenses = 'expenses';
  static const installments = 'installments';
  static const partners = 'partners';
  static const loyalty = 'loyalty';
  static const promotions = 'promotions';
  static const preOrders = 'preOrders';
  static const wholesalePricing = 'wholesalePricing';
  static const splitPayment = 'splitPayment';
  static const creditSales = 'creditSales';
  static const holdBills = 'holdBills';
  static const lowStockAlerts = 'lowStockAlerts';
  static const productTimestamps = 'productTimestamps';
  static const consolidatedBatches = 'consolidatedBatches';
  static const telegramBot = 'telegramBot';
  static const whatsappDirect = 'whatsappDirect';
  static const blindShiftClosing = 'blindShiftClosing';
  static const drawerPettyCash = 'drawerPettyCash';
  static const managerPinProtection = 'managerPinProtection';
  static const delivery = 'delivery';
  static const mobileImeiUsed = 'mobileImeiUsed';
  static const mobileWallets = 'mobileWallets';
  static const mobileRepair = 'mobileRepair';

  static const definitions = <FeatureDefinition>[
    FeatureDefinition(
      key: auth,
      label: 'المصادقة',
      description: 'تسجيل الدخول الآمن للموظفين بالرقم السري وصلاحيات كل دور وظيفي',
      coreAlwaysEnabled: true,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: pos,
      label: 'نقطة البيع',
      description: 'شاشة الكاشير الأساسية للبيع السريع ومسح الباركود وإصدار الفواتير والطباعة',
      coreAlwaysEnabled: true,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: inventory,
      label: 'المخزون',
      description: 'إدارة بطاقات الأصناف والأرصدة وأسعار التكلفة والبيع، وهي أساس تتبع البضاعة',
      coreAlwaysEnabled: true,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: inventoryLogs,
      label: 'حركات المخزن',
      description: 'توثيق كل حركة إدخال أو صرف أو تسوية وجرد بالوقت والمسؤول لمنع أي فقد في البضاعة',
      coreAlwaysEnabled: true,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: customers,
      label: 'العملاء',
      description: 'سجل بيانات العملاء وأرقام هواتفهم لربط المبيعات ومتابعة حساباتهم وتاريخ الشراء',
      coreAlwaysEnabled: true,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: purchases,
      label: 'المشتريات',
      description: 'تسجيل فواتير التوريد وتكلفة الشراء وتحديث رصيد المخزن تلقائياً عند استلام بضاعة جديدة',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: suppliers,
      label: 'الموردون',
      description: 'متابعة حسابات الموردين والدفعات والديون المستحقة لهم، تحتاجها عند الشراء بالآجل من التجار',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
      dependencies: {purchases},
    ),
    FeatureDefinition(
      key: employees,
      label: 'الموظفون',
      description: 'إدارة ملفات فريق العمل وصلاحيات كل مستخدم، مناسبة عند وجود أكثر من بائع أو كاشير',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: payroll,
      label: 'الرواتب',
      description: 'احتساب الرواتب الشهرية والبدلات والخصومات والسلف، تحتاجها لصرف مرتبات الموظفين بانتظام',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
      dependencies: {employees},
    ),
    FeatureDefinition(
      key: shifts,
      label: 'الورديات',
      description: 'فتح وإغلاق وردية لكل كاشير بعهدة محددة وتقرير Z للمبيعات، مفيدة لضبط الدرج بين الفترات',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: reports,
      label: 'التقارير',
      description: 'تقارير الأرباح والمبيعات وحركة الأصناف، تمنحك رؤية واضحة لأداء النشاط يومياً وشهرياً',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: expenses,
      label: 'المصروفات',
      description: 'تسجيل مصروفات المحل مثل الإيجار والكهرباء والنثريات لخصمها من صافي الربح الفعلي',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: installments,
      label: 'الأقساط',
      description: 'البيع بالتقسيط وإيصال الأمانة وجدولة الدفعات والتنبيه بالمتأخرات عند السماح للعميل بالتقسيط',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
      dependencies: {customers},
    ),
    FeatureDefinition(
      key: partners,
      label: 'الشركاء',
      description: 'تحديد نسب الشركاء ورأس المال والسحوبات وتوزيع الأرباح، تحتاجها إذا كان المتجر بشراكة',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: loyalty,
      label: 'الولاء',
      description: 'منح نقاط مكافأة للعملاء على المشتريات واستبدالها بخصم لاحق، مثالية لتشجيع تكرار الزيارة',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
      dependencies: {customers},
    ),
    FeatureDefinition(
      key: promotions,
      label: 'العروض الترويجية',
      description: 'إنشاء خصومات موسمية وعروض باقات وتنفيذها تلقائياً على الفواتير أثناء المواسم والتصفيات',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: preOrders,
      label: 'الحجز المسبق والعربونات',
      description: 'حجز قطع غير متوفرة حالياً واستلام عربون من العميل وتنبيهه عند وصول الشحنة من المورد',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: delivery,
      label: 'إدارة الدليفري والطيارين',
      description: 'تسجيل طلبات التوصيل ورسوم الشحن وعهدة الطيارين وتصفية حساباتهم عند الشحن للمنازل',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: wholesalePricing,
      label: 'البيع بالقطاعي والجملة',
      description: 'زر تبديل فوري في نقطة البيع بين سعر القطاعي وسعر الجملة، يحتاجه من يبيع لتجار ومستهلكين معاً',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: splitPayment,
      label: 'الدفع المجزأ',
      description: 'تقسيم سداد الفاتورة الواحدة بين الكاش والفيزا أو المحفظة، تحتاجه عند تعدد وسائل الدفع بالمحل',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: creditSales,
      label: 'البيع الآجل والشكك',
      description: 'بيع بضاعة بدفعة مقدمة أو بدونها وترحيل المتبقي على حساب العميل إذا كنت تبيع بالآجل/الشكك',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: holdBills,
      label: 'تعليق الفواتير المتعددة',
      description: 'حفظ فاتورة عميل مؤقتاً والانتقال لعميل آخر ثم استكمالها، مفيدة وقت الزحام على الكاشير',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: lowStockAlerts,
      label: 'تنبيهات نواقص المخزون',
      description: 'تنبيهك تلقائياً بالأصناف التي قاربت على النفاد تحت الحد الأدنى لإعادة طلبها قبل فوات البيع',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: productTimestamps,
      label: 'توثيق وتتبع تعديل المنتجات',
      description: 'عرض تاريخ إضافة الصنف وآخر تعديل عليه ببطاقات المخزن لمراجعة أي تغييرات بالأسعار أو الكميات',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: consolidatedBatches,
      label: 'الشحنات المجمعة وتوزيع الشحن',
      description: 'تجميع طلبات الحجز المسبق في شحنة واحدة وتوزيع تكلفة الشحن على العملاء بدقة عند الاستيراد',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: telegramBot,
      label: 'سحب رسائل تيليجرام التلقائي',
      description: 'استقبال طلبات وحجوزات العملاء من قنوات تيليجرام تلقائياً وتحويلها لمسودات جاهزة للمراجعة',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: whatsappDirect,
      label: 'تنبيهات وتحديثات الواتساب',
      description: 'فتح محادثة واتساب جاهزة للعميل برسائل الإيصال أو التذكير بالأقساط ووصول الحجوزات بنقرة',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: blindShiftClosing,
      label: 'الجرد الأعمى عند تقفيل الوردية',
      description: 'إخفاء الرصيد المتوقع بالدرج وإلزام الكاشير بعدّ الكاش الفعلي لمنع التلاعب وكشف العجز للمدير فقط',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: drawerPettyCash,
      label: 'حركات الدرج النقدية والسحب والإيداع',
      description: 'تسجيل سحب المصروفات النثرية أو إيداع الفكة داخل الدرج أثناء الوردية مع توثيق السبب',
      coreAlwaysEnabled: false,
      defaultEnabled: true,
    ),
    FeatureDefinition(
      key: managerPinProtection,
      label: 'حماية المدير بالرقم السري',
      description: 'مطالبة الكاشير برمز PIN المدير عند الخصومات الكبيرة أو المرتجعات أو تعديل الأقساط لمزيد من الرقابة',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: mobileImeiUsed,
      label: 'تتبع السيريال (IMEI) وشراء وبيع المستعمل',
      description: 'تسجيل رقم الـ IMEI وحالة البطارية والضمان لكل هاتف جديد أو مستعمل، أساسية لمحلات الموبايلات',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: mobileWallets,
      label: 'المحافظ الإلكترونية وشحن الكاش والتحويلات',
      description: 'إدارة أرصدة فودافون كاش وإنستاباي والعمولات وتحويلات الرصيد عند تقديم خدمات الكاش للعملاء',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
    FeatureDefinition(
      key: mobileRepair,
      label: 'مركز الصيانة وتذاكر الإصلاح',
      description: 'استلام أجهزة الصيانة ومتابعة الأعطال وقطع الغيار وحالة التسليم للعميل في أنشطة الصيانة والإلكترونيات',
      coreAlwaysEnabled: false,
      defaultEnabled: false,
    ),
  ];

  static final byKey = {for (final d in definitions) d.key: d};
}

@lazySingleton
class FeatureGate {
  final AppDatabase _db;
  final AuthLocalDataSource _authLocalDataSource;
  final TxWriter _txWriter;
  final BranchProvider _branchProvider;

  Map<String, bool>? _lastFeatures;
  StreamController<Map<String, bool>>? _featuresController;
  StreamSubscription? _driftFeaturesSub;

  final Map<String, String?> _lastMeta = {};
  final Map<String, StreamController<String?>> _metaControllers = {};
  final Map<String, StreamSubscription> _driftMetaSubs = {};

  FeatureGate(
    this._db,
    this._authLocalDataSource,
    this._txWriter,
    this._branchProvider,
  );

  bool _enabledFromRow(FeatureDefinition def, String? value) {
    if (def.coreAlwaysEnabled) return true;
    if (value == null) return def.defaultEnabled;
    return value == '1';
  }

  Map<String, bool> resolveEnabledMap(Map<String, String> stored) {
    final normalized = Map<String, String>.from(stored);
    // Backward compatibility: legacy shifts toggle key.
    if (!normalized.containsKey(
          FeatureKeys.byKey[FeatureKeys.shifts]!.metaKey,
        ) &&
        stored.containsKey('shifts_enabled')) {
      final legacy = stored['shifts_enabled']?.toLowerCase();
      final enabled = legacy == 'true' || legacy == '1';
      normalized[FeatureKeys.byKey[FeatureKeys.shifts]!.metaKey] = enabled
          ? '1'
          : '0';
    }

    final map = <String, bool>{};
    for (final def in FeatureKeys.definitions) {
      map[def.key] = _enabledFromRow(def, normalized[def.metaKey]);
    }
    bool changed = true;
    while (changed) {
      changed = false;
      for (final def in FeatureKeys.definitions) {
        if (map[def.key] == true) {
          for (final dep in def.dependencies) {
            if (map[dep] != true) {
              map[dep] = true;
              changed = true;
            }
          }
        }
      }
    }
    for (final def in FeatureKeys.definitions) {
      if (def.coreAlwaysEnabled) map[def.key] = true;
    }
    return map;
  }

  Stream<Map<String, bool>> watchFeatures() async* {
    if (_lastFeatures != null) {
      yield _lastFeatures!;
    } else {
      yield await getFeatures();
    }
    yield* _getOrCreateFeaturesStream();
  }

  Stream<Map<String, bool>> _getOrCreateFeaturesStream() {
    if (_featuresController == null || _featuresController!.isClosed) {
      _featuresController = StreamController<Map<String, bool>>.broadcast();
      _driftFeaturesSub = (_db.select(_db.appMeta)
            ..where((t) => t.key.like('feature.%')))
          .watch()
          .listen((rows) {
        final stored = <String, String>{for (final r in rows) r.key: r.value};
        final resolved = resolveEnabledMap(stored);
        _lastFeatures = resolved;
        if (_featuresController != null && !_featuresController!.isClosed) {
          _featuresController!.add(resolved);
        }
      });
    }
    return _featuresController!.stream;
  }

  void dispose() {
    _driftFeaturesSub?.cancel();
    _featuresController?.close();
    _featuresController = null;
    _driftFeaturesSub = null;
    for (final sub in _driftMetaSubs.values) {
      sub.cancel();
    }
    _driftMetaSubs.clear();
    for (final controller in _metaControllers.values) {
      controller.close();
    }
    _metaControllers.clear();
    _lastMeta.clear();
  }

  Future<Map<String, bool>> getFeatures() async {
    final rows = await (_db.select(
      _db.appMeta,
    )..where((t) => t.key.like('feature.%'))).get();
    final stored = <String, String>{for (final r in rows) r.key: r.value};
    final resolved = resolveEnabledMap(stored);
    _lastFeatures = resolved;
    return resolved;
  }

  Future<bool> isEnabled(String key) async {
    final map = await getFeatures();
    return map[key] ?? false;
  }

  Future<bool> isCurrentUserAdmin() async {
    final user = await _authLocalDataSource.getCachedUser();
    if (user == null) return false;
    return user.role.toLowerCase() != 'cashier';
  }

  Future<void> setFeatureEnabled(
    String key,
    bool enabled, {
    required String userId,
  }) async {
    final def = FeatureKeys.byKey[key];
    if (def == null) {
      throw Exception('ميزة غير معروفة: $key');
    }
    if (userId != 'system' && !await isCurrentUserAdmin()) {
      throw Exception('غير مصرح: تغيير إعدادات النظام متاح للمدير فقط');
    }
    if (def.coreAlwaysEnabled && !enabled) {
      throw Exception('لا يمكن تعطيل ميزة أساسية: ${def.label}');
    }

    final branchId = await _branchProvider.getBranchId();
    final current = await getFeatures();
    final storedRows = await (_db.select(
      _db.appMeta,
    )..where((t) => t.key.like('feature.%'))).get();
    final stored = <String, String>{for (final r in storedRows) r.key: r.value};

    final target = Map<String, bool>.from(current);
    target[key] = enabled;

    if (enabled) {
      for (final dep in def.dependencies) {
        target[dep] = true;
      }
    }
    if (!enabled) {
      for (final other in FeatureKeys.definitions) {
        if (other.dependencies.contains(key) &&
            (current[other.key] ?? other.defaultEnabled)) {
          throw DependencyBlockedFailure(other.key);
        }
      }
    }
    for (final d in FeatureKeys.definitions) {
      if (d.coreAlwaysEnabled) target[d.key] = true;
    }

    final changes = <MapEntry<String, bool>>[];
    for (final d in FeatureKeys.definitions) {
      final newVal = target[d.key] ?? d.defaultEnabled;
      final oldVal = current[d.key] ?? d.defaultEnabled;
      if (newVal != oldVal) {
        changes.add(MapEntry(d.key, newVal));
      }
    }
    if (changes.isEmpty) return;

    final changeDetails = <Map<String, String>>[];
    for (final change in changes) {
      final d = FeatureKeys.byKey[change.key]!;
      final metaKey = d.metaKey;
      final oldStored =
          stored[metaKey] ?? '(default:${d.defaultEnabled ? '1' : '0'})';
      final newStored = change.value ? '1' : '0';
      changeDetails.add({
        'metaKey': metaKey,
        'oldValue': oldStored,
        'newValue': newStored,
      });
    }

    // Single atomic transaction: all feature toggles + audit + sync, one shot.
    final now = DateTime.now();
    await _txWriter.write(
      writeFn: () async {
        for (final detail in changeDetails) {
          await _db
              .into(_db.appMeta)
              .insertOnConflictUpdate(
                AppMetaCompanion(
                  key: Value(detail['metaKey']!),
                  value: Value(detail['newValue']!),
                  updatedAt: Value(now),
                ),
              );
        }
      },
      branchId: branchId,
      entity: 'app_meta',
      entityId: changeDetails.length == 1
          ? changeDetails.first['metaKey']!
          : changeDetails.map((d) => d['metaKey']).join(','),
      operation: 'upsert',
      userId: userId,
      oldValue: changeDetails.length == 1
          ? changeDetails.first['oldValue']!
          : changeDetails
              .map((d) => '${d['metaKey']}=${d['oldValue']}')
              .join('|'),
      newValue: changeDetails.length == 1
          ? changeDetails.first['newValue']!
          : changeDetails
              .map((d) => '${d['metaKey']}=${d['newValue']}')
              .join('|'),
      auditAction: 'feature_toggle',
      payload: jsonEncode({
        'triggerKey': key,
        'enabled': enabled,
        'changes': changeDetails,
      }),
    );
  }

  Future<String?> getMeta(String key) async {
    final row = await (_db.select(
      _db.appMeta,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Stream<String?> watchMeta(String key) async* {
    if (_lastMeta.containsKey(key)) {
      yield _lastMeta[key];
    } else {
      final initial = await getMeta(key);
      _lastMeta[key] = initial;
      yield initial;
    }
    yield* _getOrCreateMetaStream(key);
  }

  Stream<String?> _getOrCreateMetaStream(String key) {
    var controller = _metaControllers[key];
    if (controller == null || controller.isClosed) {
      controller = StreamController<String?>.broadcast();
      _metaControllers[key] = controller;
      _driftMetaSubs[key]?.cancel();
      _driftMetaSubs[key] = (_db.select(_db.appMeta)
            ..where((t) => t.key.equals(key)))
          .watchSingleOrNull()
          .listen((row) {
        final value = row?.value;
        _lastMeta[key] = value;
        if (!controller!.isClosed) {
          controller.add(value);
        }
      });
    }
    return controller.stream;
  }

  Future<void> setMeta(
    String key,
    String value, {
    required String userId,
    bool audit = true,
  }) async {
    if (userId != 'system' && !await isCurrentUserAdmin()) {
      throw Exception('غير مصرح: تغيير إعدادات النظام متاح للمدير فقط');
    }
    final branchId = await _branchProvider.getBranchId();
    final old = await getMeta(key);
    await _txWriter.write(
      writeFn: () async {
        await _db
            .into(_db.appMeta)
            .insertOnConflictUpdate(
              AppMetaCompanion(
                key: Value(key),
                value: Value(value),
                updatedAt: Value(DateTime.now()),
              ),
            );
      },
      branchId: branchId,
      entity: 'app_meta',
      entityId: key,
      operation: 'upsert',
      userId: userId,
      oldValue: old,
      newValue: value,
      auditAction: 'settings_change',
      payload: jsonEncode({'key': key, 'value': value}),
    );
  }
}
