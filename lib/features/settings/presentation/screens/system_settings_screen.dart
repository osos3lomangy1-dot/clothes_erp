import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_strings.dart';
import '../../../../core/constants/retail_sector.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/services/app_update_service.dart';
import '../../../../core/services/crash_logger_service.dart';
import '../../../../core/services/database_reset_service.dart';
import '../../../../core/services/license_activation_service.dart';
import '../../../../core/theme/app_branding.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/arabic_text_helper.dart';
import '../../../auth/domain/models/cashier_permissions_config.dart';
import '../../../auth/presentation/cubits/auth_cubit.dart';
import '../../../auth/presentation/cubits/auth_state.dart';
import '../../../auth/presentation/widgets/manager_auth_dialog.dart';
import '../../../auth/services/cashier_permissions_service.dart';
import '../../../barcode_printing/domain/models/barcode_config.dart';
import '../../../barcode_printing/presentation/screens/barcode_customizer_screen.dart';
import '../../../barcode_printing/services/barcode_settings_service.dart';
import '../../../crash_logs/presentation/screens/crash_logs_screen.dart';
import '../../../installments/data/services/installment_automation_settings_service.dart';
import '../../../installments/data/services/manager_pin_service.dart';
import '../../../installments/domain/facades/installments_facade.dart';
import '../../../invoices/data/services/receipt_settings_service.dart';
import '../../../invoices/domain/entities/receipt_config.dart';
import '../../../invoices/presentation/screens/receipt_customizer_screen.dart';
import '../cubits/settings_cubit.dart';
import '../widgets/excel_migration_card.dart';
import '../widgets/google_drive_backup_card.dart';
import '../widgets/local_backup_card.dart';
import '../widgets/period_lock_card.dart';
import '../widgets/shortcuts_config_dialog.dart';
import '../../../pre_orders/data/services/telegram_bot_service.dart';
import '../../../pre_orders/presentation/widgets/telegram_inbox_dialog.dart';
import '../../../products/domain/entities/activity_type.dart';
import '../../data/services/activity_settings_service.dart';
import '../../../../core/services/store_presets_engine.dart';
import '../../../../core/services/hotkey_strip_service.dart';

class SystemSettingsScreen extends StatelessWidget {
  final String? initialCategory;

  const SystemSettingsScreen({super.key, this.initialCategory});

  @override
  Widget build(BuildContext context) {
    try {
      context.read<SettingsCubit>();
      return _SystemSettingsView(initialCategory: initialCategory);
    } catch (_) {
      return BlocProvider(
        create: (_) => getIt<SettingsCubit>()..start(),
        child: _SystemSettingsView(initialCategory: initialCategory),
      );
    }
  }
}

class _SettingsCategoryItem {
  final String key;
  final String label;
  final String subtitle;
  final IconData icon;
  final List<String> anyFeatureKeys;

  const _SettingsCategoryItem({
    required this.key,
    required this.label,
    required this.subtitle,
    required this.icon,
    this.anyFeatureKeys = const [],
  });

  bool isVisibleForFeatures(Map<String, bool> features) {
    if (anyFeatureKeys.isEmpty) return true;
    return anyFeatureKeys.any((k) => features[k] ?? false);
  }
}

class _SettingsSearchEntry {
  final String title;
  final String subtitle;
  final String categoryKey;
  final IconData icon;
  final List<String> keywords;
  final String? requiredFeatureKey;

  const _SettingsSearchEntry({
    required this.title,
    required this.subtitle,
    required this.categoryKey,
    required this.icon,
    this.keywords = const [],
    this.requiredFeatureKey,
  });
}

class _QuickIndustryPreset {
  final String id;
  final String title;
  final String subtitle;
  final String recommendationBadge;
  final IconData icon;
  final Map<String, bool> features;

  const _QuickIndustryPreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.recommendationBadge,
    required this.icon,
    required this.features,
  });
}

class _SystemSettingsView extends StatefulWidget {
  final String? initialCategory;

  const _SystemSettingsView({this.initialCategory});

  @override
  State<_SystemSettingsView> createState() => _SystemSettingsViewState();
}

class _SystemSettingsViewState extends State<_SystemSettingsView> {
  String? _selectedCategory;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _searchQuery = '';
  bool _isSearchFocused = false;
  final Set<int> _expandedModules = {0};

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(_onSearchFocusChanged);
  }

  void _onSearchFocusChanged() {
    if (mounted && _isSearchFocused != _searchFocus.hasFocus) {
      setState(() => _isSearchFocused = _searchFocus.hasFocus);
    }
  }

  @override
  void dispose() {
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  static const _settingsIndex = <_SettingsSearchEntry>[
    _SettingsSearchEntry(
      title: 'سلوك التقسيط التلقائي',
      subtitle: 'وجهة الزيادة، الدفع الجزئي وحد الفكة، خصم السماح، واتساب التلقائي، الترتيب الافتراضي',
      categoryKey: 'pos',
      icon: Icons.auto_awesome_rounded,
      requiredFeatureKey: FeatureKeys.installments,
      keywords: [
        'اقساط', 'تقسيط', 'قسط', 'تلقائي', 'اوتوماتيك', 'زيادة', 'وجهة الزيادة',
        'دفع جزئي', 'باقي', 'فكة', 'فكه', 'حد الفكة', 'سماح', 'جبر', 'خصم سماح',
        'واتساب', 'ايصال', 'ترتيب', 'افتراضي', 'كفيل', 'ضامن',
      ],
    ),
    _SettingsSearchEntry(
      title: 'خطط التقسيط ونسب الفوائد',
      subtitle: 'إعداد مدد الأقساط، نسب الفائدة، والمقدم الافتراضي',
      categoryKey: 'pos',
      icon: Icons.payments_rounded,
      requiredFeatureKey: FeatureKeys.installments,
      keywords: [
        'اقساط', 'تقسيط', 'قسط', 'خطط', 'فوائد', 'فائدة', 'نسبة', 'مقدم',
        'اشهر', 'سداد مبكر', 'كفيل', 'ضامن', 'قسط شهري',
      ],
    ),
    _SettingsSearchEntry(
      title: 'الرقم السري للمدير (Manager PIN)',
      subtitle: 'تفعيل وتغيير الرقم السري لتأكيد عمليات التقسيط والخصومات الحساسة',
      categoryKey: 'pos',
      icon: Icons.lock_outline_rounded,
      requiredFeatureKey: FeatureKeys.installments,
      keywords: [
        'pin', 'باسورد', 'كلمة سر', 'رقم سري', 'المدير', 'تأمين', 'قفل',
        'تقسيط', 'اقساط', 'سداد مبكر', 'الغاء عقد',
      ],
    ),
    _SettingsSearchEntry(
      title: 'الكاشير والمبيعات والضريبة والخصومات',
      subtitle: 'إعدادات نقطة البيع، ضريبة القيمة المضافة، حدود الخصم، والآجل',
      categoryKey: 'pos',
      icon: Icons.point_of_sale_rounded,
      keywords: [
        'كاشير', 'نقطة البيع', 'بيع', 'مبيعات', 'ضريبة', 'قيمة مضافة', 'vat',
        'خصم', 'خصومات', 'آجل', 'اجل', 'دفع', 'فيزا', 'كاش', 'عروض',
      ],
    ),
    _SettingsSearchEntry(
      title: 'الفاتورة الإلكترونية (ETA)',
      subtitle: 'ربط وإعدادات مصلحة الضرائب المصرية والفاتورة الإلكترونية',
      categoryKey: 'pos',
      icon: Icons.receipt_long_rounded,
      keywords: [
        'eta', 'فاتورة الكترونية', 'ضرائب', 'مصلحة الضرائب', 'توقيع الكتروني',
        'كود النشاط', 'تصدير فواتير',
      ],
    ),
    _SettingsSearchEntry(
      title: 'إيصال الطباعة والطابعات الحرارية',
      subtitle: 'تخصيص ترويسة الإيصال، اسم المحل، مقاس الورق، والطابعة الافتراضية',
      categoryKey: 'printing',
      icon: Icons.print_rounded,
      keywords: [
        'طباعة', 'طابعة', 'برنتر', 'ايصال', 'ريسيت', 'حراري', 'فاتورة',
        'ترويسة', 'شعار', 'لوجو', '80mm', '58mm',
      ],
    ),
    _SettingsSearchEntry(
      title: 'المخزون والباركود والنواقص وقوائم الأسعار',
      subtitle: 'تنبيهات نقص المخزون، طباعة ملصقات الباركود، تسعير الجملة والقطاعي',
      categoryKey: 'inventory',
      icon: Icons.inventory_2_rounded,
      keywords: [
        'مخزون', 'مخزن', 'بضاعة', 'اصناف', 'صنف', 'باركود', 'ملصق', 'ليبل',
        'نواقص', 'حد ادنى', 'جرد', 'اسعار', 'جملة', 'قطاعي', 'مشتريات',
      ],
    ),
    _SettingsSearchEntry(
      title: 'تأمين الخزينة والورديات والشركاء',
      subtitle: 'الورديات، الجرد الأعمى، المصروفات، وتوزيع أرباح الشركاء',
      categoryKey: 'treasury',
      icon: Icons.account_balance_wallet_rounded,
      keywords: [
        'خزينة', 'خزنة', 'درج', 'وردية', 'ورديات', 'شيفت', 'تقفيل',
        'جرد اعمى', 'عجز', 'زيادة', 'مصروفات', 'نثريات', 'شركاء', 'ارباح',
      ],
    ),
    _SettingsSearchEntry(
      title: 'قفل الفترة المحاسبية (Period Lock)',
      subtitle: 'منع تعديل أو حذف الفواتير والمرتجعات والمصروفات قبل تاريخ محدد',
      categoryKey: 'staff',
      icon: Icons.event_busy_rounded,
      keywords: [
        'قفل الفترة', 'فترة محاسبية', 'اقفال', 'تقفيل حسابات', 'period lock',
        'حماية التواريخ', 'منع التعديل',
      ],
    ),
    _SettingsSearchEntry(
      title: 'فريق العمل والصلاحيات والعملاء',
      subtitle: 'إدارة الموظفين، صلاحيات الكاشير، وملفات العملاء',
      categoryKey: 'staff',
      icon: Icons.groups_rounded,
      keywords: [
        'موظفين', 'فريق العمل', 'كاشير', 'صلاحيات', 'ادمن', 'مستخدمين',
        'عملاء', 'حسابات عملاء',
      ],
    ),
    _SettingsSearchEntry(
      title: 'النسخ الاحتياطي المحلي و Google Drive والمزامنة',
      subtitle: 'إنشاء واستعادة النسخ الاحتياطية على الجهاز أو السحابة',
      categoryKey: 'backup',
      icon: Icons.cloud_sync_rounded,
      keywords: [
        'نسخ احتياطي', 'باكب', 'backup', 'نسخة', 'استعادة', 'ريستور',
        'درايف', 'google drive', 'سحابي', 'مزامنة', 'داتا', 'قاعدة بيانات',
      ],
    ),
    _SettingsSearchEntry(
      title: 'استيراد وتصدير Excel (شيت الإكسيل)',
      subtitle: 'ترحيل البضاعة والعملاء وعقود الأقساط والدفعات من وإلى ملفات إكسيل',
      categoryKey: 'backup',
      icon: Icons.table_view_rounded,
      keywords: [
        'excel', 'اكسيل', 'اكسل', 'شيت', 'استيراد', 'تصدير', 'ترحيل',
        'قالب', 'تحديث بيانات', 'دفعات',
      ],
    ),
    _SettingsSearchEntry(
      title: 'سجل الأعطال والتشخيص',
      subtitle: 'عرض أخطاء النظام المسجلة وتصدير ملف التشخيص للدعم الفني',
      categoryKey: 'backup',
      icon: Icons.bug_report_outlined,
      keywords: [
        'اعطال', 'اخطاء', 'كراش', 'crash', 'تشخيص', 'دعم فني', 'لوج',
      ],
    ),
    _SettingsSearchEntry(
      title: 'بيانات المحل والمظهر والخطوط والألوان',
      subtitle: 'اسم المتجر، العنوان، الهاتف، النمط التجاري، واختصارات لوحة المفاتيح',
      categoryKey: 'store',
      icon: Icons.palette_rounded,
      keywords: [
        'محل', 'متجر', 'اسم المحل', 'بيانات المحل', 'عنوان', 'هاتف', 'تليفون',
        'مظهر', 'ثيم', 'الوان', 'خط', 'خطوط', 'هوية', 'اختصارات', 'كيبورد',
      ],
    ),
  ];

  static const _categories = <_SettingsCategoryItem>[
    _SettingsCategoryItem(
      key: 'features',
      label: 'لوحة التحكم في المزايا',
      subtitle: 'التحكم الشامل في تفعيل المزايا وموديولات النظام والأنشطة',
      icon: Icons.tune_rounded,
    ),
    _SettingsCategoryItem(
      key: 'activities',
      label: 'الأنشطة وخطوط العمل',
      subtitle: 'تخصيص أقسام المتجر، الحجز المسبق، وتيليجرام',
      icon: Icons.dashboard_customize_rounded,
    ),
    _SettingsCategoryItem(
      key: 'pos',
      label: 'نقطة البيع',
      subtitle: 'طرق الدفع، الأقساط، الآجل، والعروض',
      icon: Icons.point_of_sale_rounded,
    ),
    _SettingsCategoryItem(
      key: 'inventory',
      label: 'المخزون',
      subtitle: 'الأصناف، حركات المخزن، والمشتريات',
      icon: Icons.inventory_2_rounded,
    ),
    _SettingsCategoryItem(
      key: 'staff',
      label: 'العملاء وفريق العمل',
      subtitle: 'العملاء، الموظفون، وصلاحيات الكاشير',
      icon: Icons.groups_rounded,
    ),
    _SettingsCategoryItem(
      key: 'treasury',
      label: 'الخزينة والشركاء',
      subtitle: 'المصروفات، الشركاء، والتقارير المالية',
      icon: Icons.account_balance_wallet_rounded,
      anyFeatureKeys: [
        FeatureKeys.expenses,
        FeatureKeys.reports,
        FeatureKeys.partners,
      ],
    ),
    _SettingsCategoryItem(
      key: 'printing',
      label: 'الطباعة',
      subtitle: 'الفواتير الحرارية وملصقات الأسعار',
      icon: Icons.print_rounded,
    ),
    _SettingsCategoryItem(
      key: 'backup',
      label: 'النسخ السحابي والبيانات',
      subtitle: 'النسخ المحلي، Google Drive، و Excel',
      icon: Icons.cloud_sync_rounded,
    ),
    _SettingsCategoryItem(
      key: 'store',
      label: 'المظهر وهوية المتجر',
      subtitle: 'نمط النشاط التجاري واسم وألوان المحل',
      icon: Icons.palette_rounded,
    ),
  ];

  String _normalizeCategory(String cat) {
    if (cat == 'features' || cat == 'feature_matrix') return 'features';
    if (cat == 'activities' || cat == 'activity') return 'activities';
    if (cat == 'sales') return 'pos';
    if (cat == 'permissions') return 'staff';
    if (cat == 'data') return 'backup';
    if (cat == 'branding') return 'store';
    return cat;
  }

  String _currentCategory([SettingsState? state]) {
    if (_selectedCategory != null) {
      return _normalizeCategory(_selectedCategory!);
    }
    if (widget.initialCategory != null) {
      return _normalizeCategory(widget.initialCategory!);
    }
    return 'features';
  }

  _SettingsCategoryItem get _activeCategoryItem {
    final catKey = _currentCategory();
    return _categories.firstWhere(
      (c) => c.key == catKey,
      orElse: () => _categories.first,
    );
  }

  bool _isAdmin(BuildContext context) {
    final auth = context.read<AuthCubit>().state;
    if (auth is! AuthAuthenticated) return true;
    return auth.user.role != 'cashier';
  }

  bool _isMasterAdmin(BuildContext context) {
    final auth = context.read<AuthCubit>().state;
    if (auth is! AuthAuthenticated) return false;
    return auth.user.role == 'admin';
  }

  String _userId(BuildContext context) {
    final auth = context.read<AuthCubit>().state;
    if (auth is AuthAuthenticated) return auth.user.id;
    return 'admin';
  }

  Widget _buildAppBarLeadingInfo() {
    final activeItem = _activeCategoryItem;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            activeItem.icon,
            color: AppColors.primary,
            size: 20,
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Flexible(
                    child: Text(
                      'مركز الإعدادات الموحد',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: Color(0xFF0F172A),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: Icon(
                      Icons.chevron_left_rounded,
                      size: 16,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  Flexible(
                    child: Container(
                      key: const Key('settings_active_breadcrumb_chip'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Text(
                        activeItem.label,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF334155),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              const Text(
                'تحكم شامل في ميزات النظام وصلاحيات العمل وهوية المتجر',
                style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSpotlightSearchField(double width) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Container(
        height: 38,
        decoration: BoxDecoration(
          color: AppColors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _isSearchFocused
                ? AppColors.primary
                : AppColors.outlineVariant.withValues(alpha: 0.8),
            width: _isSearchFocused ? 1.4 : 1.0,
          ),
        ),
        child: TextField(
          key: const Key('settings_search_field'),
          controller: _searchCtrl,
          focusNode: _searchFocus,
          onChanged: (val) {
            setState(() {
              _searchQuery = val.trim();
            });
          },
          style: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 13,
            color: AppColors.onSurface,
          ),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'ابحث عن ميزة، قسم، أو صلاحية...',
            hintStyle: TextStyle(
              fontFamily: 'Cairo',
              color: Colors.grey.shade500,
              fontSize: 12,
            ),
            prefixIcon: Icon(
              Icons.search_rounded,
              color: AppColors.primary,
              size: 18,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            suffixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            suffixIcon: _searchQuery.isNotEmpty
                ? IconButton(
                    key: const Key('settings_search_clear_btn'),
                    icon: const Icon(Icons.clear, size: 16),
                    splashRadius: 16,
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {
                        _searchQuery = '';
                      });
                    },
                  )
                : null,
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 9,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = _isAdmin(context);
    if (!isAdmin) {
      return const Scaffold(
        backgroundColor: Color(0xFFF8FAFC),
        body: Center(
          child: Text(
            'إعدادات النظام متاحة للمدير فقط',
            style: TextStyle(fontSize: 16, color: Color(0xFF64748B)),
          ),
        ),
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          _searchFocus.requestFocus();
        },
        const SingleActivator(LogicalKeyboardKey.f1): () {
          ShortcutsConfigDialog.show(context);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xFFF8FAFC),
          appBar: AppBar(
            toolbarHeight: 64,
            titleSpacing: 20,
            automaticallyImplyLeading: false,
            title: LayoutBuilder(
              builder: (context, constraints) {
                final availableWidth = constraints.maxWidth;
                final isWide = availableWidth >= 950;
                final leadingInfo = _buildAppBarLeadingInfo();

                if (availableWidth < 700) {
                  return Row(
                    children: [
                      Expanded(child: leadingInfo),
                      const SizedBox(width: 10),
                      _buildSpotlightSearchField(180.0),
                    ],
                  );
                }

                if (!isWide) {
                  return Row(
                    children: [
                      Expanded(child: leadingInfo),
                      const SizedBox(width: 16),
                      _buildSpotlightSearchField(
                        (availableWidth * 0.35).clamp(200.0, 320.0),
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Flexible(child: leadingInfo),
                    const SizedBox(width: 24),
                    _buildSpotlightSearchField(380.0),
                    const Spacer(),
                  ],
                );
              },
            ),
            backgroundColor: Colors.white,
            foregroundColor: AppColors.onSurface,
            elevation: 0,
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(height: 1, color: AppColors.outlineVariant),
            ),
          ),
          body: BlocBuilder<SettingsCubit, SettingsState>(
            builder: (context, state) {
              if (state.isLoading && state.features.isEmpty) {
                return const Center(child: CircularProgressIndicator());
              }

              final currentCat = _currentCategory(state);
              final activeCategoryItem = _categories.firstWhere(
                (c) => c.key == currentCat,
                orElse: () => _categories.first,
              );
              final installmentsEnabled =
                  state.features[FeatureKeys.installments] ?? false;
              final creditSalesEnabled =
                  state.features[FeatureKeys.creditSales] ?? true;
              final lowStockAlertsEnabled =
                  state.features[FeatureKeys.lowStockAlerts] ?? true;
              final userId = _userId(context);

              if (_searchQuery.isNotEmpty) {
                return _buildSearchResults(state, userId);
              }

              return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Settings Sidebar (Right rail in RTL) ──
              Container(
                key: const Key('settings_sidebar_container'),
                width: 220,
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border(
                    left: BorderSide(color: AppColors.outlineVariant),
                  ),
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      alignment: Alignment.centerRight,
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AppColors.outlineVariant),
                        ),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.tune_rounded,
                            size: 16,
                            color: Color(0xFF64748B),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'أقسام الإعدادات',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 8,
                        ),
                        children: [
                          for (final cat in _categories)
                            if (cat.isVisibleForFeatures(state.features))
                              _SidebarNavItem(
                              item: cat,
                              selected: currentCat == cat.key,
                              onTap: () =>
                                  setState(() => _selectedCategory = cat.key),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // ── Main Content Area (Left rail in RTL) ──
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: currentCat == 'features' ? 780 : 860,
                    ),
                    child: ListView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 24,
                      ),
                      children: [
                        // Category Header (hidden for 'features' to eliminate redundancy)
                        if (currentCat != 'features') ...[
                          _CategoryHeader(
                            icon: activeCategoryItem.icon,
                            label: activeCategoryItem.label,
                            subtitle: activeCategoryItem.subtitle,
                          ),
                          const SizedBox(height: 24),
                        ],

                        // ─── لوحة التحكم الشاملة في المزايا (Master Modular Feature Hub) ───
                        if (currentCat == 'features') ...[
                          _buildQuickSetupWizardBanner(state, userId),
                          const SizedBox(height: 14),
                          _buildIndustryPresetsStrip(state, userId),
                          const SizedBox(height: 20),
                          _buildMasterFeatureModules(state, userId),
                          const SizedBox(height: 32),
                        ],

                        // ─── 0. الأنشطة وخطوط العمل (Activities & Telegram) ───
                        if (currentCat == 'activities') ...[
                          _sectionTitle('العزل التشغيلي ونمط الأنشطة'),
                          _PureHospitalityIsolationCard(userId: userId),
                          const SizedBox(height: 16),
                          _sectionTitle('أقسام المنتجات والأنشطة التجارية'),
                          _ActivitiesMasterSettingsCard(userId: userId),
                          const SizedBox(height: 24),
                          _sectionTitle('مجمع وبوت تيليجرام للحجوزات والطلبيات'),
                          _TelegramBotSettingsCard(userId: userId),
                        ],

                        // ─── 1. نقطة البيع والمبيعات (POS) ───
                        if (currentCat == 'pos') ...[
                          _sectionTitle('ميزات البيع والتسويق'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.local_offer_rounded,
                                  title: 'ميزات البيع والعروض الترويجية',
                                  subtitle:
                                      'التحكم في الميزات الإضافية لشاشة البيع وخدمات العملاء',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  title: 'شاشة الكاشير ونقطة البيع',
                                  description:
                                      'المحرك الأساسي لعمليات البيع، مسح الباركود، الفواتير الفورية، وتطبيق الخصومات',
                                  isCore: true,
                                  isEnabled: true,
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_promotions_toggle'),
                                  title: 'العروض والخصومات الترويجية',
                                  description:
                                      'تفعيل إنشاء عروض الخصم المباشر، باقات الشراء، والخصومات المئوية المؤقتة',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.promotions] ??
                                      false,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.promotions,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_loyalty_toggle'),
                                  title: 'برنامج ولاء ونقاط العملاء',
                                  description:
                                      'احتساب نقاط مكافآت للمشتريات واستبدالها برصيد أو خصومات في الفواتير القادمة',
                                  dependencyInfo: 'يعتمد على: العملاء',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.loyalty] ??
                                      false,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.loyalty,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key(
                                    'feature_installments_master_toggle',
                                  ),
                                  title: 'نظام البيع بالتقسيط وإيصالات الأمانة',
                                  description:
                                      'تمكين البيع بنظام الأقساط الشهرية، احتساب المرابحة، جدولة السداد، وإيصالات الأمانة والتحصيل القضائي',
                                  dependencyInfo: 'يعتمد على: العملاء',
                                  isCore: false,
                                  isEnabled: installmentsEnabled,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.installments,
                                    v,
                                    userId,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('طرق الدفع المعتمدة في الكاشير'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.payments_rounded,
                                  title: 'طرق الدفع المقبولة',
                                  subtitle:
                                      'حدد طرق الدفع التي تظهر للكاشير أثناء تقفيل الفاتورة (يلزم طريقة واحدة على الأقل)',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text(
                                    'نقدي (Cash)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  subtitle: const Text(
                                    'الدفع الفوري بالدرج والنقدية',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF64748B),
                                    ),
                                  ),
                                  activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                                  value: state.cashEnabled,
                                  onChanged: (v) => _setPaymentMethod(
                                    context,
                                    'payment.cash',
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 1,
                                  color: AppColors.outlineVariant,
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text(
                                    'بطاقة بنكية / فيزا (Card)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  subtitle: const Text(
                                    'الدفع عبر ماكينات نقاط البيع والمحافظ الإلكترونية',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF64748B),
                                    ),
                                  ),
                                  activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                                  value: state.cardEnabled,
                                  onChanged: (v) => _setPaymentMethod(
                                    context,
                                    'payment.card',
                                    v,
                                    userId,
                                  ),
                                ),
                                if (creditSalesEnabled) ...[
                                  Divider(
                                    height: 1,
                                    color: AppColors.outlineVariant,
                                  ),
                                  SwitchListTile(
                                    key: const Key('payment_credit_toggle'),
                                    contentPadding: EdgeInsets.zero,
                                    title: const Text(
                                      'آجل (البيع على الحساب)',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                      ),
                                    ),
                                    subtitle: const Text(
                                      'تسجيل الفاتورة في ذمة العميل مع متابعة التحصيل لاحقاً',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF64748B),
                                      ),
                                    ),
                                    activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                                    value: state.creditPaymentEnabled,
                                    onChanged: (v) => _setPaymentMethod(
                                      context,
                                      'payment.credit',
                                      v,
                                      userId,
                                    ),
                                  ),
                                ],
                                if (installmentsEnabled) ...[
                                  Divider(
                                    height: 1,
                                    color: AppColors.outlineVariant,
                                  ),
                                  SwitchListTile(
                                    key: const Key('payment_installment_toggle'),
                                    contentPadding: EdgeInsets.zero,
                                    title: const Text(
                                      'تقسيط (عقود وجدولة أقساط)',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                      ),
                                    ),
                                    subtitle: const Text(
                                      'إتاحة زر التقسيط وإصدار عقد تقسيط ذكي ومطالبة الضامن',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF64748B),
                                      ),
                                    ),
                                    activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                                    value: state.installmentPaymentEnabled,
                                    onChanged: (v) => _setPaymentMethod(
                                      context,
                                      'payment.installment',
                                      v,
                                      userId,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (creditSalesEnabled) ...[
                            const SizedBox(height: 20),
                            _sectionTitle('إعدادات الدفع الآجل (البيع على الحساب)'),
                            _CreditSalesSettingsSection(userId: userId),
                          ],
                          if (installmentsEnabled) ...[
                            const SizedBox(height: 20),
                            _sectionTitle('إعدادات التقسيط والأمان'),
                            const _InstallmentSettingsSection(),
                          ],
                        ],

                        // ─── 2. المخزون والتوريد (Inventory) ───
                        if (currentCat == 'inventory') ...[
                          _sectionTitle('المخزون وحركات المستودع'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.warehouse_rounded,
                                  title: 'إدارة المستودع والأصناف',
                                  subtitle:
                                      'ميزات تتبع المنتجات والأصناف والتدقيق المخزني',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  title: 'إدارة المخزون ودليل المنتجات',
                                  description:
                                      'تتبع أرصدة المنتجات، المقاسات، الألوان، الباركودات، وأسعار التكلفة والبيع',
                                  isCore: true,
                                  isEnabled: true,
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  title: 'سجل حركات المخزن والتدقيق المخزني',
                                  description:
                                      'توثيق كل حركة إضافة، بيع، مرتجع، إهلاك، أو تسوية جردية مع هوية المستخدم والتوقيت',
                                  isCore: true,
                                  isEnabled: true,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('التوريد وإدارة الموردين'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.local_shipping_rounded,
                                  title: 'المشتريات والموردون',
                                  subtitle:
                                      'إثبات بضاعة الموردين وتتبع المديونيات وجداول السداد',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_purchases_toggle'),
                                  title: 'فواتير المشتريات واستلام الشحنات',
                                  description:
                                      'إثبات بضاعة الموردين وتحديث التكلفة وكميات المستودع آلياً عند الاستلام',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.purchases] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.purchases,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_suppliers_toggle'),
                                  title: 'دليل وحسابات الموردين',
                                  description:
                                      'متابعة كشوفات حساب الموردين، الدفعات المسددة، والمبالغ المتبقية في الذمة',
                                  dependencyInfo: 'يعتمد على: المشتريات',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.suppliers] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.suppliers,
                                    v,
                                    userId,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (lowStockAlertsEnabled) ...[
                            const SizedBox(height: 20),
                            _sectionTitle('الرقابة المخزنية الذكية'),
                            _cardWrapper(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEF3C7),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(
                                      Icons.lightbulb_outline_rounded,
                                      color: Color(0xFFD97706),
                                      size: 22,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  const Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'تنبيهات حد الطلب والجرد الدوري',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 14,
                                            color: Color(0xFF0F172A),
                                          ),
                                        ),
                                        SizedBox(height: 4),
                                        Text(
                                          'يقوم النظام بمراقبة حد إعادة الطلب تلقائياً، وإشعارك عند اقتراب نفاذ أي مقاس أو لون لتفادي توقف المبيعات.',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: Color(0xFF64748B),
                                            height: 1.4,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],

                        // ─── 3. العملاء وفريق العمل (Staff) ───
                        if (currentCat == 'staff') ...[
                          _sectionTitle('شؤون العملاء'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.person_pin_rounded,
                                  title: 'قاعدة بيانات العملاء',
                                  subtitle:
                                      'دليل العملاء وحسابات الديون والائتمان',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  title: 'دليل العملاء وحسابات الديون',
                                  description:
                                      'حفظ بيانات العملاء، أرقام الهواتف، كشف حساب المشتريات، والحدود الائتمانية للآجل والتقسيط',
                                  isCore: true,
                                  isEnabled: true,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('فريق العمل والرواتب والورديات'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.badge_rounded,
                                  title: 'شؤون الموظفين والورديات',
                                  subtitle:
                                      'إدارة المستخدمين، كشوف الرواتب، وجداول الورديات',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_employees_toggle'),
                                  title: 'إدارة الموظفين ومستخدمي النظام',
                                  description:
                                      'إنشاء حسابات المستخدمين وتحديد الأدوار (مدير / كاشير) وكلمات المرور',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.employees] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.employees,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_payroll_toggle'),
                                  title:
                                      'مسير الرواتب والمستحقات والخصومات',
                                  description:
                                      'تسجيل السلف، المكافآت، الخصومات الشهرية، وصرف الرواتب من الخزينة',
                                  dependencyInfo: 'يعتمد على: الموظفون',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.payroll] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.payroll,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_shifts_toggle'),
                                  title: 'إدارة الورديات وتقفيل اليومية',
                                  description:
                                      'فتح وردية كاشير بعهدة أولية، ومطابقة الكاش الفعلي مع المسجل بالنظام عند الإغلاق',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.shifts] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.shifts,
                                    v,
                                    userId,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('صلاحيات الكاشير الموثوق'),
                          _CashierPermissionsSettingsCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('بوابة المزود / الدعم الفني (Super Admin PIN)'),
                          _SuperAdminLockCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('قفل الفترة المحاسبية'),
                          const PeriodLockCard(),
                        ],

                        // ─── 4. الخزينة والشركاء (Treasury) ───
                        if (currentCat == 'treasury') ...[
                          _sectionTitle('العمليات المالية والتقارير'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.monetization_on_rounded,
                                  title: 'الخزينة والمصروفات النثرية',
                                  subtitle:
                                      'توثيق حركة النقدية والمصروفات التشغيلية والتقارير المالية',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_expenses_toggle'),
                                  title: 'إدارة المصروفات النثرية والتشغيلية',
                                  description:
                                      'تسجيل مصاريف المحل اليومية والشهرية (إيجار، كهرباء، بوفيه، نقل) وتأثيرها على صافي الأرباح',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.expenses] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.expenses,
                                    v,
                                    userId,
                                  ),
                                ),
                                Divider(
                                  height: 16,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_reports_toggle'),
                                  title: 'التقارير الإدارية والمالية الشاملة',
                                  description:
                                      'كشوف الأرباح والخسائر، حركة الخزينة، تقارير مبيعات الأصناف، وتقارير أداء الكاشير',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.reports] ??
                                      true,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.reports,
                                    v,
                                    userId,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('الشركاء ورؤوس الأموال'),
                          _cardWrapper(
                            child: Column(
                              children: [
                                _cardHeader(
                                  icon: Icons.handshake_rounded,
                                  title: 'حسابات الشركاء وتوزيع الأرباح',
                                  subtitle:
                                      'إدارة مساهمات الشركاء والمسحوبات وتوزيع صافي الأرباح',
                                ),
                                Divider(
                                  height: 24,
                                  color: AppColors.outlineVariant,
                                ),
                                _buildFeatureItem(
                                  key: const Key('feature_partners_toggle'),
                                  title: 'نظام الشركاء ورؤوس الأموال',
                                  description:
                                      'إدارة حصص الشركاء في رأس مال المتجر، تسجيل المسحوبات الشخصية، والتوزيع الدوري للأرباح',
                                  isCore: false,
                                  isEnabled:
                                      state.features[FeatureKeys.partners] ??
                                      false,
                                  onChanged: (v) => _toggleFeature(
                                    context,
                                    FeatureKeys.partners,
                                    v,
                                    userId,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('الأمان والرقابة المالية'),
                          _cardWrapper(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFECFDF5),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Icon(
                                    Icons.verified_user_rounded,
                                    color: Color(0xFF10B981),
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                const Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'سجل التدقيق المالي المحمي (Audit Trail)',
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                          color: Color(0xFF0F172A),
                                        ),
                                      ),
                                      SizedBox(height: 4),
                                      Text(
                                        'جميع العمليات المالية وحركات الخزينة وسندات الصرف والقبض تُوثق في سجل تدقيق محمي لا يمكن حذفه للحفاظ على الشفافية والمساءلة.',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: Color(0xFF64748B),
                                          height: 1.4,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],

                        // ─── 5. الطباعة والباركود (Printing) ───
                        if (currentCat == 'printing') ...[
                          _sectionTitle('تخصيص الفاتورة والإيصال'),
                          _ReceiptCustomizerSettingsCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('تخصيص ملصقات واستيكرات الباركود'),
                          _BarcodeCustomizerSettingsCard(userId: userId),
                        ],

                        // ─── 6. النسخ السحابي والبيانات (Backup) ───
                        if (currentCat == 'backup') ...[
                          _sectionTitle('النسخ الاحتياطي المحلي'),
                          LocalBackupCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('النسخ الاحتياطي على Google Drive'),
                          GoogleDriveBackupCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('تصدير واستيراد البيانات (Excel)'),
                          ExcelMigrationCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('المزامنة السحابية'),
                          _cardWrapper(
                            child: SwitchListTile(
                              key: const Key('cloud_sync_toggle'),
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'تفعيل المزامنة السحابية (اختياري)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                              subtitle: const Text(
                                'عند التعطيل يعمل النظام محلياً بالكامل (Offline-First) بدون أي اتصال بالإنترنت.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                              secondary: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: state.cloudSyncEnabled
                                      ? AppColors.primary.withValues(alpha: 0.1)
                                      : const Color(0xFFF1F5F9),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  state.cloudSyncEnabled
                                      ? Icons.cloud_done_rounded
                                      : Icons.cloud_off_rounded,
                                  color: state.cloudSyncEnabled
                                      ? AppColors.primary
                                      : const Color(0xFF94A3B8),
                                  size: 22,
                                ),
                              ),
                              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                              value: state.cloudSyncEnabled,
                              onChanged: (v) async {
                                final err = await context
                                    .read<SettingsCubit>()
                                    .setCloudSyncEnabled(v, userId);
                                if (err != null && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(err),
                                      backgroundColor: AppColors.error,
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('الدعم الفني والتشخيص'),
                          _cardWrapper(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'تصدير تقرير التشخيص وملفات النظام لإرسالها لفريق الدعم الفني والمطور عند وجود استفسار أو مشكلة تقنية.',
                                  style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: [
                                    ElevatedButton.icon(
                                      key: const Key('export_diagnostic_report_settings_button'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.primary,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                      ),
                                      onPressed: () => _exportDiagnosticSupportReport(context),
                                      icon: const Icon(Icons.file_download_outlined, size: 18),
                                      label: const Text('تصدير تقرير الدعم الفني', style: TextStyle(fontWeight: FontWeight.bold)),
                                    ),
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: AppColors.primary,
                                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                                        side: const BorderSide(color: Color(0xFFCBD5E1)),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                      ),
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute(builder: (_) => const CrashLogsScreen()),
                                        );
                                      },
                                      icon: const Icon(Icons.bug_report_outlined, size: 18),
                                      label: const Text('فتح سجلات الأعطال', style: TextStyle(fontWeight: FontWeight.bold)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('ترخيص وتفعيل النظام (License & Activation)'),
                          const _LicenseActivationCard(),
                          if (_isMasterAdmin(context)) ...[
                            const SizedBox(height: 20),
                            _sectionTitle('قناة التحديثات (تجريبية Beta / مستقرة Stable)'),
                            _UpdateChannelSettingsCard(userId: userId),
                            const SizedBox(height: 24),
                            _sectionTitle('منطقة العمليات المتقدمة للآدمن (تهيئة النظام وتصفير البيانات)'),
                            _AdminDangerZoneResetCard(userId: userId),
                          ],
                        ],

                        // ─── 7. المظهر وهوية المتجر (Store / Branding) ───
                        if (currentCat == 'store') ...[
                          _sectionTitle('نمط النشاط ونوع المتجر'),
                          _SectorModeSettingsCard(userId: userId),
                          const SizedBox(height: 20),
                          _sectionTitle('هوية النظام والألوان (الاسم والمظهر)'),
                          _BrandingSettingsCard(userId: userId),
                        ],

                        const SizedBox(height: 32),
                        const Center(
                          child: Text(
                            'كل تعديل في الإعدادات يُسجَّل فورياً في سجل تدقيق النظام.',
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
    ),
  );
  }

  Widget _buildSearchResults(SettingsState state, String userId) {
    final query = _searchQuery.trim();

    final matchedEntries = _settingsIndex
        .where(
          (entry) =>
              entry.requiredFeatureKey == null ||
              (state.features[entry.requiredFeatureKey!] ?? false),
        )
        .map(
          (entry) => (
            entry: entry,
            score: ArabicTextHelper.matchScore(
              title: entry.title,
              subtitle: entry.subtitle,
              keywords: entry.keywords,
              query: query,
            ),
          ),
        )
        .where((e) => e.score > 0)
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    final matchedFeatures = FeatureKeys.definitions.where((def) {
      final breadcrumb = _getFeatureModuleBreadcrumb(def.key);
      return ArabicTextHelper.matchesFlexibleTokens(
        '${def.label} ${def.description} ${def.key} $breadcrumb',
        query,
      );
    }).toList();

    final matchedCategories = _categories.where((cat) {
      if (!cat.isVisibleForFeatures(state.features)) return false;
      return ArabicTextHelper.matchesFlexibleTokens(
        '${cat.label} ${cat.subtitle} ${cat.key}',
        query,
      );
    }).toList();

    final matchedActivities = ActivityType.values.where((act) {
      return ArabicTextHelper.matchesFlexibleTokens(
        '${act.label} ${act.name}',
        query,
      );
    }).toList();

    final matchedPresets = StorePreset.values.where((p) {
      return ArabicTextHelper.matchesFlexibleTokens(
        '${p.title} ${p.description} ${p.name}',
        query,
      );
    }).toList();

    final hasResults = matchedEntries.isNotEmpty ||
        matchedFeatures.isNotEmpty ||
        matchedCategories.isNotEmpty ||
        matchedActivities.isNotEmpty ||
        matchedPresets.isNotEmpty;

    return ListView(
      key: const Key('settings_search_results_list'),
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'نتائج البحث عن "$_searchQuery"',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
            TextButton.icon(
              key: const Key('settings_clear_search_btn'),
              onPressed: () {
                _searchCtrl.clear();
                setState(() => _searchQuery = '');
              },
              icon: const Icon(Icons.close, size: 16),
              label: const Text('مسح البحث والعودة للقائمة'),
            ),
          ],
        ),
        const SizedBox(height: 16),

        if (!hasResults)
          Container(
            padding: const EdgeInsets.all(40),
            alignment: Alignment.center,
            child: Column(
              children: [
                Icon(
                  Icons.search_off_rounded,
                  size: 48,
                  color: Colors.grey.shade400,
                ),
                const SizedBox(height: 12),
                Text(
                  'لا توجد إعدادات أو ميزات مطابقة لـ "$_searchQuery"',
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 14),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: const Icon(Icons.clear_all_rounded, size: 16),
                  label: const Text('مسح البحث'),
                ),
              ],
            ),
          ),

        if (matchedEntries.isNotEmpty) ...[
          _sectionTitle('الإعدادات الفرعية المطابقة (${matchedEntries.length})'),
          _cardWrapper(
            child: Column(
              children: matchedEntries.map((item) {
                final entry = item.entry;
                final catLabel = _categories
                    .where((c) => c.key == entry.categoryKey)
                    .map((c) => c.label)
                    .firstOrNull;
                return ListTile(
                  key: Key('settings_search_entry_${entry.categoryKey}_${entry.title}'),
                  leading: Icon(entry.icon, color: AppColors.primary),
                  title: Text(
                    entry.title,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    catLabel != null ? '$catLabel — ${entry.subtitle}' : entry.subtitle,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
                  onTap: () {
                    _searchCtrl.clear();
                    setState(() {
                      _searchQuery = '';
                      _selectedCategory = entry.categoryKey;
                    });
                  },
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
        ],

        if (matchedFeatures.isNotEmpty) ...[
          _sectionTitle('الميزات والإعدادات المطابقة (${matchedFeatures.length})'),
          _cardWrapper(
            child: Column(
              children: matchedFeatures.map((def) {
                final isEnabled = state.features[def.key] ?? false;
                final breadcrumb = _getFeatureModuleBreadcrumb(def.key);
                return Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$breadcrumb > ${def.label}',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            if (def.description.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                def.description,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Color(0xFF475569),
                                  height: 1.35,
                                ),
                              ),
                            ],
                            const SizedBox(height: 2),
                            Text(
                              'رمز الميزة: ${def.key}${def.coreAlwaysEnabled ? " (ميزة أساسية)" : ""}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Switch(
                        key: Key('feature_switch_${def.key}'),
                        value: isEnabled,
                        activeThumbColor: AppColors.secondary,
                        activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                        inactiveThumbColor: Colors.white,
                        inactiveTrackColor: const Color(0xFFE2E8F0),
                        onChanged: def.coreAlwaysEnabled
                            ? null
                            : (val) => _toggleFeature(
                                  context,
                                  def.key,
                                  val,
                                  userId,
                                ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
        ],

        if (matchedCategories.isNotEmpty) ...[
          _sectionTitle('أقسام الإعدادات (${matchedCategories.length})'),
          _cardWrapper(
            child: Column(
              children: matchedCategories.map((cat) {
                return ListTile(
                  leading: Icon(cat.icon, color: AppColors.primary),
                  title: Text(cat.label, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(cat.subtitle, style: const TextStyle(fontSize: 12)),
                  trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
                  onTap: () {
                    _searchCtrl.clear();
                    setState(() {
                      _searchQuery = '';
                      _selectedCategory = cat.key;
                    });
                  },
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
        ],

        if (matchedActivities.isNotEmpty) ...[
          _sectionTitle('الأنشطة التجارية المطابقة (${matchedActivities.length})'),
          _cardWrapper(
            child: Column(
              children: matchedActivities.map((act) {
                return ListTile(
                  leading: Icon(Icons.storefront_rounded, color: AppColors.primary),
                  title: Text(act.label, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('النشاط: ${act.name}', style: const TextStyle(fontSize: 12)),
                  trailing: TextButton(
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {
                        _searchQuery = '';
                        _selectedCategory = 'activities';
                      });
                    },
                    child: const Text('الذهاب لإعدادات الأنشطة'),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
        ],

        if (matchedPresets.isNotEmpty) ...[
          _sectionTitle('القوالب التجارية المطابقة (${matchedPresets.length})'),
          _cardWrapper(
            child: Column(
              children: matchedPresets.map((p) {
                return ListTile(
                  leading: Icon(Icons.palette_rounded, color: AppColors.primary),
                  title: Text(p.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('نمط القالب: ${p.name} - ${p.description}', style: const TextStyle(fontSize: 12)),
                  trailing: TextButton(
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {
                        _searchQuery = '';
                        _selectedCategory = 'store';
                      });
                    },
                    child: const Text('الذهاب لإعدادات المتجر'),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
        ],

        _cardWrapper(
          child: ListTile(
            leading: Icon(Icons.keyboard_rounded, color: AppColors.primary),
            title: const Text('تخصيص اختصارات لوحة المفاتيح', style: TextStyle(fontWeight: FontWeight.bold)),
            subtitle: const Text('تعديل مفاتيح البيع السريع والتنقل بين الحقول [F1]'),
            trailing: ElevatedButton.icon(
              key: const Key('open_shortcuts_config_btn'),
              onPressed: () => ShortcutsConfigDialog.show(context),
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('تعديل الاختصارات'),
            ),
          ),
        ),
      ],
    );
  }


  Future<void> _toggleFeature(
    BuildContext context,
    String key,
    bool value,
    String userId,
  ) async {
    if (getIt.isRegistered<FeatureGate>()) {
      final unlocked = await ManagerAuthHelper.ensureSuperAdminUnlocked(
        context,
        gate: getIt<FeatureGate>(),
        actionLabel: 'تعديل موديولات الباقة',
      );
      if (!unlocked || !context.mounted) return;
    }
    final err = await context.read<SettingsCubit>().toggleFeature(
          key,
          value,
          userId,
        );
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err), backgroundColor: AppColors.error),
      );
    }
  }

  Future<void> _setPaymentMethod(
    BuildContext context,
    String key,
    bool value,
    String userId,
  ) async {
    final err = await context.read<SettingsCubit>().setPaymentMethod(
          key,
          value,
          userId,
        );
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err), backgroundColor: AppColors.error),
      );
    }
  }

  Future<void> _exportDiagnosticSupportReport(BuildContext context) async {
    try {
      final reportContent = await CrashLoggerService.generateDiagnosticReport();
      final nowStr = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'تصدير تقرير الدعم الفني',
        fileName: 'bay3ah_diagnostic_report_$nowStr.log',
        type: FileType.custom,
        allowedExtensions: ['log', 'txt'],
      );
      if (path != null) {
        final finalPath = (path.toLowerCase().endsWith('.log') || path.toLowerCase().endsWith('.txt'))
            ? path
            : '$path.log';
        final file = File(finalPath);
        await file.writeAsString(reportContent, flush: true);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('تم تصدير تقرير الدعم الفني بنجاح:\n$finalPath'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('تعذر تصدير تقرير الدعم الفني: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  // ─── 1. كارت مزايا الكاشير ونقطة البيع (POS) ───
  // ─── أنماط الأنشطة الجاهزة بنقرة واحدة (Quick Industry Presets) ───
  static const List<_QuickIndustryPreset> _quickPresets = [
    _QuickIndustryPreset(
      id: 'boutique',
      title: 'متجر ملابس وأزياء',
      subtitle: 'مقاسات وألوان، باركود، دليفري، فواتير معلقة',
      recommendationBadge: 'موصى به للأزياء',
      icon: Icons.checkroom_rounded,
      features: {
        FeatureKeys.wholesalePricing: true,
        FeatureKeys.splitPayment: true,
        FeatureKeys.holdBills: true,
        FeatureKeys.delivery: true,
        FeatureKeys.lowStockAlerts: true,
        FeatureKeys.productTimestamps: true,
        FeatureKeys.shifts: true,
        FeatureKeys.expenses: true,
        FeatureKeys.reports: true,
        FeatureKeys.managerPinProtection: true,
        FeatureKeys.installments: false,
        FeatureKeys.preOrders: false,
        FeatureKeys.consolidatedBatches: false,
        FeatureKeys.telegramBot: false,
      },
    ),
    _QuickIndustryPreset(
      id: 'wholesale',
      title: 'تجارة جملة وتوزيع',
      subtitle: 'أسعار جملة، بيع آجل، كشوف حسابات موردين',
      recommendationBadge: 'موصى به للجملة',
      icon: Icons.warehouse_rounded,
      features: {
        FeatureKeys.wholesalePricing: true,
        FeatureKeys.splitPayment: true,
        FeatureKeys.creditSales: true,
        FeatureKeys.purchases: true,
        FeatureKeys.suppliers: true,
        FeatureKeys.consolidatedBatches: true,
        FeatureKeys.lowStockAlerts: true,
        FeatureKeys.reports: true,
        FeatureKeys.shifts: true,
        FeatureKeys.expenses: true,
        FeatureKeys.partners: true,
        FeatureKeys.installments: false,
        FeatureKeys.loyalty: false,
      },
    ),
    _QuickIndustryPreset(
      id: 'home_appliances',
      title: 'مفروشات وأجهزة منزلية',
      subtitle: 'تقسيط ومرابحة، بيع بالأمتار، إيصالات أمانة',
      recommendationBadge: 'موصى به للأجهزة',
      icon: Icons.chair_rounded,
      features: {
        FeatureKeys.installments: true,
        FeatureKeys.creditSales: true,
        FeatureKeys.purchases: true,
        FeatureKeys.suppliers: true,
        FeatureKeys.splitPayment: true,
        FeatureKeys.holdBills: true,
        FeatureKeys.reports: true,
        FeatureKeys.shifts: true,
        FeatureKeys.expenses: true,
        FeatureKeys.telegramBot: false,
        FeatureKeys.consolidatedBatches: false,
      },
    ),
    _QuickIndustryPreset(
      id: 'minimal_pos',
      title: 'كاشير سريع ومبسط',
      subtitle: 'بيع نقدي سريع، واجهة مبسطة ومخزن خفيف',
      recommendationBadge: 'موصى به للسرعة',
      icon: Icons.flash_on_rounded,
      features: {
        FeatureKeys.shifts: true,
        FeatureKeys.reports: true,
        FeatureKeys.wholesalePricing: false,
        FeatureKeys.splitPayment: false,
        FeatureKeys.creditSales: false,
        FeatureKeys.installments: false,
        FeatureKeys.delivery: false,
        FeatureKeys.preOrders: false,
        FeatureKeys.loyalty: false,
        FeatureKeys.promotions: false,
        FeatureKeys.suppliers: false,
        FeatureKeys.consolidatedBatches: false,
        FeatureKeys.telegramBot: false,
      },
    ),
  ];

  bool _isPresetActive(_QuickIndustryPreset preset, Map<String, bool> currentFeatures) {
    for (final entry in preset.features.entries) {
      final currentVal = currentFeatures[entry.key] ??
          FeatureKeys.byKey[entry.key]?.defaultEnabled ??
          false;
      if (currentVal != entry.value) {
        return false;
      }
    }
    return true;
  }

  void _promptApplyPreset(
    BuildContext context,
    _QuickIndustryPreset preset,
    String userId,
  ) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(preset.icon, color: AppColors.primary, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'تطبيق نمط "${preset.title}"',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'سيتم ضبط وتكييف ميزات النظام تلقائياً لتناسب "${preset.title}".',
                style: const TextStyle(fontSize: 13, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ملخص الإعداد: ${preset.subtitle}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'يمكنك دائماً إعادة تعديل أي ميزة يدوياً في أي وقت.',
                      style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            key: const Key('confirm_apply_preset_btn'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              final cubit = context.read<SettingsCubit>();
              for (final entry in preset.features.entries) {
                await cubit.toggleFeature(entry.key, entry.value, userId);
              }
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('تم تطبيق نمط "${preset.title}" بنجاح'),
                    backgroundColor: AppColors.secondary,
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 3),
                  ),
                );
              }
            },
            child: const Text('تأكيد التطبيق'),
          ),
        ],
      ),
    );
  }

  String _featureDescription(String featureKey, [String fallback = '']) {
    final desc = FeatureKeys.byKey[featureKey]?.description ?? '';
    return desc.isNotEmpty ? desc : fallback;
  }

  Widget _buildQuickSetupWizardBanner(SettingsState state, String userId) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.outlineVariant),
            ),
            child: Icon(Icons.auto_fix_high_rounded, size: 20, color: AppColors.primary),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'مراجعة سريعة لقالب النشاط والمزايا التجارية والداخلية',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'أعد ضبط الأقسام التجارية والرقابية بشرح مفصل دون المساس ببيانات العملاء أو الفواتير أو الحسابات.',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            key: const Key('open_quick_setup_wizard_btn'),
            onPressed: () => _openQuickSetupWizardDialog(context, state, userId),
            icon: Icon(Icons.tune_rounded, size: 17, color: AppColors.primary),
            label: Text(
              'معالج تهيئة المتجر السريع',
              style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.primary),
            ),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: AppColors.primary),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openQuickSetupWizardDialog(
    BuildContext context,
    SettingsState state,
    String userId,
  ) async {
    final settingsCubit = context.read<SettingsCubit>();
    StorePreset initialPreset = StorePreset.fashion;
    if (getIt.isRegistered<FeatureGate>()) {
      final gate = getIt<FeatureGate>();
      final savedCode = await gate.getMeta('store.preset');
      if (savedCode != null) {
        initialPreset = StorePreset.values.firstWhere(
          (p) => p.code == savedCode,
          orElse: () => StorePreset.fashion,
        );
      }
    }
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => _QuickSetupWizardDialog(
        initialPreset: initialPreset,
        initialFeatures: Map<String, bool>.from(state.features),
        onSave: (selectedPreset, applyPresetActivities, updatedFeatures) async {
          if (applyPresetActivities &&
              getIt.isRegistered<FeatureGate>() &&
              getIt.isRegistered<ActivitySettingsService>()) {
            await StorePresetsEngine.applyPreset(
              preset: selectedPreset,
              featureGate: getIt<FeatureGate>(),
              activityService: getIt<ActivitySettingsService>(),
              userId: userId,
            );
          }

          final orderedEnable = <String>[
            for (final def in FeatureKeys.definitions)
              if (!def.coreAlwaysEnabled && (updatedFeatures[def.key] ?? false))
                def.key,
          ];
          final orderedDisable = <String>[
            for (final def in FeatureKeys.definitions.reversed)
              if (!def.coreAlwaysEnabled && !(updatedFeatures[def.key] ?? false))
                def.key,
          ];
          for (final key in orderedEnable) {
            await settingsCubit.toggleFeature(key, true, userId);
          }
          for (final key in orderedDisable) {
            await settingsCubit.toggleFeature(key, false, userId);
          }
        },
      ),
    );
  }

  Widget _buildIndustryPresetsStrip(SettingsState state, String userId) {
    final currentFeatures = state.features;
    return Container(
      height: 42,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          for (int i = 0; i < _quickPresets.length; i++) ...[
            Expanded(
              child: _buildPresetCard(
                preset: _quickPresets[i],
                isActive: _isPresetActive(_quickPresets[i], currentFeatures),
                onTap: () => _promptApplyPreset(context, _quickPresets[i], userId),
              ),
            ),
            if (i < _quickPresets.length - 1) const SizedBox(width: 4),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetCard({
    required _QuickIndustryPreset preset,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: Key('preset_card_${preset.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: isActive ? AppColors.primary : Colors.white,
          borderRadius: BorderRadius.circular(7),
          border: isActive
              ? null
              : Border.all(color: const Color(0xFFE2E8F0)),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.18),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              preset.icon,
              size: 16,
              color: isActive ? AppColors.secondary : const Color(0xFF64748B),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                preset.title,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: isActive ? FontWeight.bold : FontWeight.w600,
                  color: isActive ? Colors.white : const Color(0xFF334155),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isActive) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: AppColors.secondary.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'مطبق حالياً ✓',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: AppColors.secondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _getFeatureModuleBreadcrumb(String featureKey) {
    switch (featureKey) {
      case FeatureKeys.pos:
      case FeatureKeys.wholesalePricing:
      case FeatureKeys.splitPayment:
      case FeatureKeys.creditSales:
      case FeatureKeys.installments:
      case FeatureKeys.holdBills:
      case FeatureKeys.promotions:
      case FeatureKeys.loyalty:
        return 'المبيعات ونقطة البيع والعملاء';
      case FeatureKeys.inventory:
      case FeatureKeys.inventoryLogs:
      case FeatureKeys.purchases:
      case FeatureKeys.suppliers:
      case FeatureKeys.lowStockAlerts:
      case FeatureKeys.productTimestamps:
        return 'المخازن والتوريد والتسعير';
      case FeatureKeys.delivery:
      case FeatureKeys.preOrders:
      case FeatureKeys.consolidatedBatches:
      case FeatureKeys.telegramBot:
      case FeatureKeys.whatsappDirect:
        return 'التوصيل والدليفري والتجارة الحديثة';
      case FeatureKeys.shifts:
      case FeatureKeys.blindShiftClosing:
      case FeatureKeys.drawerPettyCash:
      case FeatureKeys.expenses:
      case FeatureKeys.reports:
      case FeatureKeys.partners:
        return 'الخزينة والمالية والورديات';
      case FeatureKeys.employees:
      case FeatureKeys.payroll:
      case FeatureKeys.managerPinProtection:
        return 'فريق العمل والأمان والرقابة';
      default:
        return 'مركز الإعدادات الموحد';
    }
  }

  // ─── لوحة القيادة الموحدة للمزايا (5 موديولات رئيسية بالأكورديون) ───
  Widget _buildMasterFeatureModules(SettingsState state, String userId) {
    return Column(
      children: [
        _buildModule0(state, userId),
        const SizedBox(height: 12),
        _buildModule1(state, userId),
        const SizedBox(height: 12),
        _buildModule2(state, userId),
        const SizedBox(height: 12),
        _buildModule3(state, userId),
        const SizedBox(height: 12),
        _buildModule4(state, userId),
      ],
    );
  }

  Widget _buildAccordionCard({
    required int index,
    required IconData icon,
    required String title,
    required String subtitle,
    required int enabledCount,
    required int totalCount,
    required List<Widget> children,
  }) {
    final isExpanded = _expandedModules.contains(index);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isExpanded
              ? AppColors.primary.withValues(alpha: 0.25)
              : AppColors.outlineVariant,
          width: isExpanded ? 1.2 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          InkWell(
            key: Key('module_header_$index'),
            onTap: () {
              setState(() {
                if (_expandedModules.contains(index)) {
                  _expandedModules.remove(index);
                } else {
                  _expandedModules.add(index);
                }
              });
            },
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: AppColors.primary, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF0F172A),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF0FDFA),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: AppColors.secondary.withValues(alpha: 0.3),
                                ),
                              ),
                              child: Text(
                                '$enabledCount من $totalCount مفعّل',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.secondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF64748B),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedRotation(
                    turns: isExpanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: Color(0xFF64748B),
                      size: 22,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, color: AppColors.outlineVariant),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: children,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ─── موديول 0: المبيعات ونقطة البيع والعملاء (8 مزايا) ───
  Widget _buildModule0(SettingsState state, String userId) {
    final wholesale = state.features[FeatureKeys.wholesalePricing] ?? true;
    final split = state.features[FeatureKeys.splitPayment] ?? true;
    final credit = state.features[FeatureKeys.creditSales] ?? true;
    final hold = state.features[FeatureKeys.holdBills] ?? true;
    final promo = state.features[FeatureKeys.promotions] ?? false;
    final loyalty = state.features[FeatureKeys.loyalty] ?? false;
    final installments = state.features[FeatureKeys.installments] ?? false;

    final enabledCount = 1 +
        (wholesale ? 1 : 0) +
        (split ? 1 : 0) +
        (credit ? 1 : 0) +
        (hold ? 1 : 0) +
        (promo ? 1 : 0) +
        (loyalty ? 1 : 0) +
        (installments ? 1 : 0);

    return _buildAccordionCard(
      index: 0,
      icon: Icons.point_of_sale_rounded,
      title: 'المبيعات ونقطة البيع والعملاء',
      subtitle: 'التحكم في وظائف المبيعات، التسعير، طرق السداد، وإدارة الفواتير والعملاء',
      enabledCount: enabledCount,
      totalCount: 8,
      children: [
        _buildFeatureItem(
          title: 'شاشة الكاشير ونقطة البيع',
          description: _featureDescription(FeatureKeys.pos),
          isCore: true,
          isEnabled: true,
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_wholesale_pricing_toggle'),
          title: 'البيع بسعر القطاعي والجملة',
          description: _featureDescription(FeatureKeys.wholesalePricing),
          isCore: false,
          isEnabled: wholesale,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.wholesalePricing, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_split_payment_toggle'),
          title: 'الدفع المجزأ',
          description: _featureDescription(FeatureKeys.splitPayment),
          isCore: false,
          isEnabled: split,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.splitPayment, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_credit_sales_toggle'),
          title: 'البيع الآجل والشكك',
          description: _featureDescription(FeatureKeys.creditSales),
          dependencyInfo: 'يعتمد على: العملاء',
          isCore: false,
          isEnabled: credit,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.creditSales, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_hold_bills_toggle'),
          title: 'فواتير متعددة وتعليق الفاتورة',
          description: _featureDescription(FeatureKeys.holdBills),
          isCore: false,
          isEnabled: hold,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.holdBills, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_promotions_toggle'),
          title: 'العروض والخصومات الترويجية',
          description: _featureDescription(FeatureKeys.promotions),
          isCore: false,
          isEnabled: promo,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.promotions, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_loyalty_toggle'),
          title: 'برنامج ولاء ونقاط العملاء',
          description: _featureDescription(FeatureKeys.loyalty),
          dependencyInfo: 'يعتمد على: العملاء',
          isCore: false,
          isEnabled: loyalty,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.loyalty, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_installments_master_toggle'),
          title: 'نظام البيع بالتقسيط وإيصالات الأمانة',
          description: _featureDescription(FeatureKeys.installments),
          dependencyInfo: 'يعتمد على: العملاء',
          isCore: false,
          isEnabled: installments,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.installments, v, userId),
        ),
      ],
    );
  }

  // ─── موديول 1: المخازن والتوريد والتسعير (6 مزايا) ───
  Widget _buildModule1(SettingsState state, String userId) {
    final purchases = state.features[FeatureKeys.purchases] ?? true;
    final suppliers = state.features[FeatureKeys.suppliers] ?? true;
    final lowStock = state.features[FeatureKeys.lowStockAlerts] ?? true;
    final timestamps = state.features[FeatureKeys.productTimestamps] ?? true;

    final enabledCount = 2 +
        (purchases ? 1 : 0) +
        (suppliers ? 1 : 0) +
        (lowStock ? 1 : 0) +
        (timestamps ? 1 : 0);

    return _buildAccordionCard(
      index: 1,
      icon: Icons.inventory_2_rounded,
      title: 'المخازن والتوريد والتسعير',
      subtitle: 'التحكم في دليل الأصناف، المشتريات، الموردين، وتتبع الحركات والحد الأدنى',
      enabledCount: enabledCount,
      totalCount: 6,
      children: [
        _buildFeatureItem(
          title: 'إدارة المخزون ودليل المنتجات',
          description: _featureDescription(FeatureKeys.inventory),
          isCore: true,
          isEnabled: true,
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          title: 'سجل حركات المخزن والتدقيق المخزني',
          description: _featureDescription(FeatureKeys.inventoryLogs),
          isCore: true,
          isEnabled: true,
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_purchases_toggle'),
          title: 'إدارة المشتريات وفواتير الشراء',
          description: _featureDescription(FeatureKeys.purchases),
          isCore: false,
          isEnabled: purchases,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.purchases, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_suppliers_toggle'),
          title: 'دليل الموردين وحسابات التوريد',
          description: _featureDescription(FeatureKeys.suppliers),
          dependencyInfo: 'يعتمد على: المشتريات',
          isCore: false,
          isEnabled: suppliers,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.suppliers, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_low_stock_alerts_toggle'),
          title: 'تنبيهات النواقص والحد الأدنى للمخزون',
          description: _featureDescription(FeatureKeys.lowStockAlerts),
          isCore: false,
          isEnabled: lowStock,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.lowStockAlerts, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_product_timestamps_toggle'),
          title: 'عرض تواريخ التعديل والإنشاء على كروت المنتجات',
          description: _featureDescription(FeatureKeys.productTimestamps),
          isCore: false,
          isEnabled: timestamps,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.productTimestamps, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.dashboard_customize_rounded, size: 18, color: AppColors.primary),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تخصيص أقسام الأنشطة (ملابس، أحذية، إكسسوارات، أدوات منزلية)',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      'التحكم في ظهور أو إخفاء حقول المقاسات والضمان والألوان في شاشة الإضافة ونقطة البيع',
                      style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  setState(() {
                    _selectedCategory = 'activities';
                  });
                },
                icon: const Icon(Icons.arrow_back_rounded, size: 15),
                label: const Text('إدارة الأنشطة'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ─── موديول 2: التوصيل والدليفري والتجارة الحديثة (5 مزايا) ───
  Widget _buildModule2(SettingsState state, String userId) {
    final delivery = state.features[FeatureKeys.delivery] ?? false;
    final preOrders = state.features[FeatureKeys.preOrders] ?? false;
    final consolidated = state.features[FeatureKeys.consolidatedBatches] ?? true;
    final telegram = state.features[FeatureKeys.telegramBot] ?? true;
    final whatsapp = state.features[FeatureKeys.whatsappDirect] ?? true;

    final enabledCount = (delivery ? 1 : 0) +
        (preOrders ? 1 : 0) +
        (consolidated ? 1 : 0) +
        (telegram ? 1 : 0) +
        (whatsapp ? 1 : 0);

    return _buildAccordionCard(
      index: 2,
      icon: Icons.local_shipping_rounded,
      title: 'التوصيل والدليفري والتجارة الحديثة',
      subtitle: 'إدارة طلبات الحجز المسبق، الشحنات المجمعة، وتكامل تيليجرام وواتساب',
      enabledCount: enabledCount,
      totalCount: 5,
      children: [
        _buildFeatureItem(
          key: const Key('feature_delivery_toggle'),
          title: 'إدارة وتتبع الدليفري والطيارين',
          description: _featureDescription(FeatureKeys.delivery),
          isCore: false,
          isEnabled: delivery,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.delivery, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_pre_orders_toggle'),
          title: 'موديول الحجز المسبق والطلبات الخاصة',
          description: _featureDescription(FeatureKeys.preOrders),
          isCore: false,
          isEnabled: preOrders,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.preOrders, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_consolidated_batches_toggle'),
          title: 'الشحنات المجمعة وتوزيع الشحن',
          description: _featureDescription(FeatureKeys.consolidatedBatches),
          dependencyInfo: 'يعتمد على: الحجز المسبق',
          isCore: false,
          isEnabled: consolidated,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.consolidatedBatches, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_telegram_bot_toggle'),
          title: 'سحب رسائل تيليجرام التلقائي',
          description: _featureDescription(FeatureKeys.telegramBot),
          dependencyInfo: 'يعتمد على: الحجز المسبق',
          isCore: false,
          isEnabled: telegram,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.telegramBot, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_whatsapp_direct_toggle'),
          title: 'تنبيهات وتحديثات العملاء عبر واتساب',
          description: _featureDescription(FeatureKeys.whatsappDirect),
          dependencyInfo: 'يعتمد على: الحجز المسبق',
          isCore: false,
          isEnabled: whatsapp,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.whatsappDirect, v, userId),
        ),
      ],
    );
  }

  // ─── موديول 3: الخزينة والمالية والورديات (6 مزايا) ───
  Widget _buildModule3(SettingsState state, String userId) {
    final shifts = state.features[FeatureKeys.shifts] ?? true;
    final blindShift = state.features[FeatureKeys.blindShiftClosing] ?? false;
    final drawer = state.features[FeatureKeys.drawerPettyCash] ?? true;
    final expenses = state.features[FeatureKeys.expenses] ?? true;
    final reports = state.features[FeatureKeys.reports] ?? true;
    final partners = state.features[FeatureKeys.partners] ?? false;

    final enabledCount = (shifts ? 1 : 0) +
        (blindShift ? 1 : 0) +
        (drawer ? 1 : 0) +
        (expenses ? 1 : 0) +
        (reports ? 1 : 0) +
        (partners ? 1 : 0);

    return _buildAccordionCard(
      index: 3,
      icon: Icons.account_balance_wallet_rounded,
      title: 'الخزينة والمالية والورديات',
      subtitle: 'إدارة دورة الكاش، إغلاق الوردية، التقارير المالية، وتوزيع الأرباح',
      enabledCount: enabledCount,
      totalCount: 6,
      children: [
        _buildFeatureItem(
          key: const Key('feature_shifts_toggle'),
          title: 'إدارة الورديات وتقفيل الكاشير',
          description: _featureDescription(FeatureKeys.shifts),
          isCore: false,
          isEnabled: shifts,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.shifts, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_blind_shift_closing_toggle'),
          title: 'الجرد الأعمى عند تقفيل الوردية',
          description: _featureDescription(FeatureKeys.blindShiftClosing),
          dependencyInfo: 'يعتمد على: الورديات',
          isCore: false,
          isEnabled: blindShift,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.blindShiftClosing, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_drawer_petty_cash_toggle'),
          title: 'حركات الدرج النقدية (مصروفات نثرية / إيداع)',
          description: _featureDescription(FeatureKeys.drawerPettyCash),
          dependencyInfo: 'يعتمد على: الورديات',
          isCore: false,
          isEnabled: drawer,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.drawerPettyCash, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_expenses_toggle'),
          title: 'المصروفات اليومية وسجل النثريات',
          description: _featureDescription(FeatureKeys.expenses),
          isCore: false,
          isEnabled: expenses,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.expenses, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_reports_toggle'),
          title: 'التقارير المالية والتحليلية',
          description: _featureDescription(FeatureKeys.reports),
          isCore: false,
          isEnabled: reports,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.reports, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_partners_toggle'),
          title: 'حسابات الشركاء وتوزيع الأرباح',
          description: _featureDescription(FeatureKeys.partners),
          isCore: false,
          isEnabled: partners,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.partners, v, userId),
        ),
      ],
    );
  }

  // ─── موديول 4: فريق العمل والأمان والرقابة (5 مزايا) ───
  Widget _buildModule4(SettingsState state, String userId) {
    final employees = state.features[FeatureKeys.employees] ?? true;
    final payroll = state.features[FeatureKeys.payroll] ?? true;
    final pinProtection = state.features[FeatureKeys.managerPinProtection] ?? false;

    final enabledCount = (employees ? 1 : 0) +
        (payroll ? 1 : 0) +
        (pinProtection ? 1 : 0) +
        2;

    return _buildAccordionCard(
      index: 4,
      icon: Icons.admin_panel_settings_rounded,
      title: 'فريق العمل والأمان والرقابة',
      subtitle: 'إدارة شؤون الموظفين، الرواتب، حماية المدير بـ PIN، وصلاحيات الكاشير',
      enabledCount: enabledCount,
      totalCount: 5,
      children: [
        _buildFeatureItem(
          key: const Key('feature_employees_toggle'),
          title: 'شؤون الموظفين وفريق العمل',
          description: _featureDescription(FeatureKeys.employees),
          isCore: false,
          isEnabled: employees,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.employees, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_payroll_toggle'),
          title: 'مسير الرواتب والمستحقات',
          description: _featureDescription(FeatureKeys.payroll),
          dependencyInfo: 'يعتمد على: الموظفون',
          isCore: false,
          isEnabled: payroll,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.payroll, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        _buildFeatureItem(
          key: const Key('feature_manager_pin_protection_toggle'),
          title: 'طلب الرقم السري للمدير عند الخصم أو المرتجع',
          description: _featureDescription(FeatureKeys.managerPinProtection),
          isCore: false,
          isEnabled: pinProtection,
          onChanged: (v) => _toggleFeature(context, FeatureKeys.managerPinProtection, v, userId),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.shield_outlined, size: 18, color: AppColors.primary),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'صلاحيات الكاشير الدقيقة وتحديد سقف الخصم',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      'قفل حذف الصنف، سقف الخصم المسموح، وإلزام تصفير الفواتير',
                      style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                key: const Key('open_cashier_permissions_btn'),
                onPressed: () {
                  setState(() {
                    _selectedCategory = 'staff';
                  });
                },
                icon: const Icon(Icons.arrow_back_rounded, size: 15),
                label: const Text('ضبط الصلاحيات'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 16, color: AppColors.outlineVariant),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.history_edu_rounded, size: 18, color: AppColors.primary),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'سجلات تدقيق العمليات الحساسة والأخطاء',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      'مراجعة سجلات الأخطاء البرمجية والعمليات الإدارية الحساسة',
                      style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                key: const Key('open_audit_crash_logs_btn'),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const CrashLogsScreen()),
                  );
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                label: const Text('عرض السجلات'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }


  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, top: 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: Color(0xFF0F172A),
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _cardWrapper({
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(18),
    Key? key,
  }) {
    return Card(
      key: key,
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: padding,
        child: child,
      ),
    );
  }

  Widget _cardHeader({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: AppColors.primary, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14.5,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF64748B),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFeatureItem({
    required String title,
    required String description,
    required bool isEnabled,
    required bool isCore,
    String? dependencyInfo,
    ValueChanged<bool>? onChanged,
    Key? key,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isEnabled ? Colors.white : const Color(0xFFF8FAFC).withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                    if (isCore) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: const Color(0xFFE2E8F0),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 11,
                              color: Color(0xFF64748B),
                            ),
                            SizedBox(width: 3),
                            Text(
                              'أساسي مفعّل',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF475569),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Color(0xFF64748B),
                    height: 1.35,
                  ),
                ),
                if (dependencyInfo != null) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      dependencyInfo,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: Color(0xFFD97706),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isCore)
            const Switch(
              value: true,
              onChanged: null,
            )
          else
            Switch(
              key: key,
              value: isEnabled,
              onChanged: onChanged,
              activeThumbColor: AppColors.secondary,
              activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              inactiveThumbColor: Colors.white,
              inactiveTrackColor: const Color(0xFFE2E8F0),
            ),
        ],
      ),
    );
  }
}

// ─── Sidebar Nav Item Widget ───
class _SidebarNavItem extends StatelessWidget {
  final _SettingsCategoryItem item;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarNavItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: selected
            ? AppColors.primary.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: selected
                  ? Border.all(
                      color: AppColors.primary.withValues(alpha: 0.25),
                      width: 1.2,
                    )
                  : null,
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: selected
                        ? AppColors.primary
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    item.icon,
                    size: 18,
                    color: selected ? Colors.white : const Color(0xFF64748B),
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected ? FontWeight.bold : FontWeight.w600,
                      color: selected
                          ? AppColors.primary
                          : const Color(0xFF0F172A),
                    ),
                  ),
                ),
                if (selected)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.primary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Category Header Widget ───
class _CategoryHeader extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;

  const _CategoryHeader({
    required this.icon,
    required this.label,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppColors.primary, size: 26),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Cashier Permissions Settings Card ───
class _CashierPermissionsSettingsCard extends StatefulWidget {
  final String userId;

  const _CashierPermissionsSettingsCard({required this.userId});

  @override
  State<_CashierPermissionsSettingsCard> createState() =>
      _CashierPermissionsSettingsCardState();
}

class _CashierPermissionsSettingsCardState
    extends State<_CashierPermissionsSettingsCard> {
  late CashierPermissionsConfig _config;

  @override
  void initState() {
    super.initState();
    _config = CashierPermissionsService.current;
  }

  Future<void> _update(CashierPermissionsConfig newConfig) async {
    try {
      final authState = context.read<AuthCubit>().state;
      if (authState is AuthAuthenticated &&
          authState.user.role.toLowerCase() != 'admin') {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: AppColors.error,
            content: Text('تعديل صلاحيات الموظفين متاح لمدير النظام (Admin) فقط'),
          ),
        );
        return;
      }
    } catch (_) {}

    if (getIt.isRegistered<AppDatabase>() &&
        await ManagerAuthHelper.hasActiveAdminUser()) {
      if (!mounted) return;
      final approved = await ManagerAuthHelper.requestManagerApproval(
        context,
        title: 'تأكيد تعديل صلاحيات الموظفين',
        message:
            'يرجى إدخال كلمة مرور مدير النظام (Admin) لحفظ تعديلات الصلاحيات.',
        requireAdminOnly: true,
      );
      if (!approved || !mounted) return;
    }

    setState(() => _config = newConfig);
    final gate = getIt<FeatureGate>();
    await CashierPermissionsService.save(
      gate,
      newConfig,
      userId: widget.userId,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم تحديث صلاحيات الكاشير بنجاح'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final features = context.watch<SettingsCubit>().state.features;
    final creditSalesEnabled = features[FeatureKeys.creditSales] ?? true;
    final installmentsEnabled = features[FeatureKeys.installments] ?? false;
    final expensesEnabled = features[FeatureKeys.expenses] ?? true;
    final purchasesAndSuppliersEnabled =
        (features[FeatureKeys.purchases] ?? true) &&
        (features[FeatureKeys.suppliers] ?? true);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.shield_rounded, color: AppColors.primary, size: 20),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'صلاحيات الكاشير الموثوق (Trusted Cashier)',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'حدد الميزات المسموح بها للكاشير، وتظل باقي العمليات الحساسة محجوبة للمدير فقط.',
                        style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(height: 24, color: AppColors.outlineVariant),
            if (creditSalesEnabled) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('السماح بالبيع الآجل (على الحساب)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                subtitle: const Text('تمكين الكاشير من اختيار الدفع الآجل وربط الفاتورة بمديونية العميل', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                value: _config.allowCreditSale,
                onChanged: (v) => _update(_config.copyWith(allowCreditSale: v)),
              ),
              Divider(height: 1, color: AppColors.outlineVariant),
            ],
            if (installmentsEnabled) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('السماح ببيع الأقساط (عقود التقسيط)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                subtitle: const Text('تمكين الكاشير من إنشاء وجدولة عقود أقساط جديدة للعميل من شاشة البيع', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                value: _config.allowInstallments,
                onChanged: (v) => _update(_config.copyWith(allowInstallments: v)),
              ),
              Divider(height: 1, color: AppColors.outlineVariant),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('السماح باستلام شحنات بضاعة للمخزن', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('إظهار شاشة استلام البضاعة (الشحنة الجديدة) وتحديث كميات المخزن', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _config.allowGoodsIntake,
              onChanged: (v) => _update(_config.copyWith(allowGoodsIntake: v)),
            ),
            Divider(height: 1, color: AppColors.outlineVariant),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('السماح بإضافة وتعديل بيانات العملاء', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('إتاحة شاشة سجل العملاء للكاشير لتسجيل عميل جديد أو تحديث بياناته', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _config.allowManageCustomers,
              onChanged: (v) => _update(_config.copyWith(allowManageCustomers: v)),
            ),
            Divider(height: 1, color: AppColors.outlineVariant),
            if (expensesEnabled) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('السماح بتسجيل مصروفات نثرية من الدرج', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                subtitle: const Text('تمكين الكاشير من إثبات مصاريف يومية صغيرة (بوفيه/نظافة) تخصم من الدرج', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                value: _config.allowCashExpenses,
                onChanged: (v) => _update(_config.copyWith(allowCashExpenses: v)),
              ),
              Divider(height: 1, color: AppColors.outlineVariant),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('السماح بالاطلاع على سجل الفواتير العامة', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('إتاحة فواتير المحل والورديات السابقة كاملة (بدلاً من الاقتصار على فواتير ورديته)', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _config.allowViewInvoicesHistory,
              onChanged: (v) => _update(_config.copyWith(allowViewInvoicesHistory: v)),
            ),
            Divider(height: 1, color: AppColors.outlineVariant),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('السماح بخصم يدوي استثنائي على الفاتورة', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('تمكين الكاشير من إدخال خصم يدوي إضافي دون طلب موافقة المدير', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _config.allowManualDiscount,
              onChanged: (v) => _update(_config.copyWith(allowManualDiscount: v)),
            ),
            Divider(height: 1, color: AppColors.outlineVariant),
            if (purchasesAndSuppliersEnabled) ...[
              SwitchListTile(
                key: const Key('cashier_perm_allow_purchases'),
                contentPadding: EdgeInsets.zero,
                title: const Text('السماح بالاطلاع على فواتير المشتريات والتوريد', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                subtitle: const Text('إتاحة شاشة المشتريات للكاشير لمتابعة فواتير وشحنات التوريد من الموردين', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
                value: _config.allowViewPurchases,
                onChanged: (v) => _update(_config.copyWith(allowViewPurchases: v)),
              ),
              Divider(height: 1, color: AppColors.outlineVariant),
            ],
            SwitchListTile(
              key: const Key('cashier_perm_prevent_below_cost'),
              contentPadding: EdgeInsets.zero,
              title: const Text('منع البيع بأقل من سعر التكلفة', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('يتطلب اعتماد المدير بالرقم السري إذا قل سعر البيع عن التكلفة', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _config.preventBelowCostSale,
              onChanged: (v) => _update(_config.copyWith(preventBelowCostSale: v)),
            ),
            Divider(height: 1, color: AppColors.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'الحد الأقصى لنسبة الخصم المسموحة للكاشير',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                      ),
                      Text(
                        '${_config.maxDiscountPercent.toStringAsFixed(0)}%',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: AppColors.primary,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    key: const Key('cashier_perm_max_discount_slider'),
                    value: _config.maxDiscountPercent.clamp(0.0, 100.0),
                    min: 0,
                    max: 100,
                    divisions: 20,
                    label: '${_config.maxDiscountPercent.toStringAsFixed(0)}%',
                    onChanged: (v) => _update(_config.copyWith(maxDiscountPercent: v)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Installment Settings Section ───
class _InstallmentSettingsSection extends StatefulWidget {
  const _InstallmentSettingsSection();

  @override
  State<_InstallmentSettingsSection> createState() =>
      _InstallmentSettingsSectionState();
}

class _InstallmentSettingsSectionState
    extends State<_InstallmentSettingsSection> {
  bool _pinRequired = true;
  bool _pinSet = false;
  bool _loading = true;
  bool _applyingPolicy = false;
  InstallmentAutomationSettings _autoSettings =
      const InstallmentAutomationSettings();
  final TextEditingController _thresholdCtrl = TextEditingController(text: '5');

  @override
  void initState() {
    super.initState();
    _loadPinStatus();
  }

  @override
  void dispose() {
    _thresholdCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPinStatus() async {
    final pinSvc = getIt<ManagerPinService>();
    final required = await pinSvc.isPinRequired();
    final set = await pinSvc.isPinSet();
    var autoSettings = const InstallmentAutomationSettings();
    if (getIt.isRegistered<InstallmentAutomationSettingsService>()) {
      autoSettings =
          await getIt<InstallmentAutomationSettingsService>().load();
    }
    if (mounted) {
      setState(() {
        _pinRequired = required;
        _pinSet = set;
        _autoSettings = autoSettings;
        _thresholdCtrl.text =
            (autoSettings.smallRemainderThresholdPiasters / 100)
                .toStringAsFixed(
                  autoSettings.smallRemainderThresholdPiasters % 100 == 0
                      ? 0
                      : 2,
                );
        _loading = false;
      });
    }
  }

  Future<void> _saveAutoSettings(InstallmentAutomationSettings updated) async {
    setState(() => _autoSettings = updated);
    if (getIt.isRegistered<InstallmentAutomationSettingsService>()) {
      await getIt<InstallmentAutomationSettingsService>().save(updated);
    }
  }

  Future<void> _applyAutomationPolicyToExisting() async {
    if (_applyingPolicy) return;
    setState(() => _applyingPolicy = true);
    try {
      await _saveAutoSettings(_autoSettings);
      if (!getIt.isRegistered<InstallmentsFacade>()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('خدمة العقود غير متاحة حالياً'),
            ),
          );
        }
        return;
      }
      final count = await getIt<InstallmentsFacade>()
          .applyAutomationPolicyToExistingContracts(_autoSettings);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor:
              count > 0 ? Colors.green.shade700 : const Color(0xFF334155),
          content: Text(
            count > 0
                ? 'تم ترحيل وإقفال $count قسط في العقود الحالية بنجاح'
                : 'لا توجد أقساط جزئية مستوفية للشروط في العقود الحالية',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.error,
          content: Text('تعذر تطبيق الترحيل التلقائي على العقود الحالية: $e'),
        ),
      );
    } finally {
      if (mounted) setState(() => _applyingPolicy = false);
    }
  }

  String _userId(BuildContext context) {
    final auth = context.read<AuthCubit>().state;
    if (auth is AuthAuthenticated) return auth.user.id;
    return 'admin';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Card(
        key: const Key('installment_settings_section'),
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: AppColors.outlineVariant),
        ),
        child: const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    final pinSvc = getIt<ManagerPinService>();
    return Card(
      key: const Key('installment_settings_section'),
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            SwitchListTile(
              key: const Key('installment_pin_required_toggle'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'طلب الرقم السري للمدير (Manager PIN) في التقسيط',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: const Text(
                'تأكيد المدير عند إنشاء عقد تقسيط، تسجيل دفعة، التسوية المبكرة، أو الإلغاء',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _pinRequired,
              onChanged: (v) async {
                final uid = _userId(context);
                await pinSvc.setPinRequired(required: v, userId: uid);
                if (mounted) {
                  setState(() => _pinRequired = v);
                }
              },
            ),
            Divider(height: 16, color: AppColors.outlineVariant),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: _pinRequired,
              title: const Text(
                'الرقم السري للمدير',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: Text(
                !_pinRequired
                    ? 'معطّل حالياً في التقسيط'
                    : (_pinSet ? 'الرقم السري مُعيَّن' : 'لم يتم تعيين الرقم السري بعد'),
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              trailing: OutlinedButton(
                onPressed: _pinRequired ? () => _showSetPinDialog(context) : null,
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: AppColors.primary),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Text(_pinSet ? 'تغيير' : 'تعيين'),
              ),
            ),
            Divider(height: 24, color: AppColors.outlineVariant),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'سلوك التقسيط التلقائي',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
            const SizedBox(height: 4),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'تحديد التصرف الافتراضي عند الدفع بالزيادة أو النقص أو خصم السماح لتسريع عمل الكاشير',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
            ),
            const SizedBox(height: 12),
            _buildDropdownSetting<InstallmentExcessBehavior>(
              key: const Key('auto_excess_behavior_dropdown'),
              title: 'عند دفع مبلغ أكبر من قيمة القسط (الزيادة)',
              subtitle: _autoSettings.excessBehavior ==
                      InstallmentExcessBehavior.next
                  ? 'تلقائياً: تخصم الزيادة من القسط التالي مباشرة'
                  : 'تلقائياً: ترحّل الزيادة لتخفيض آخر قسط في العقد',
              value: _autoSettings.excessBehavior,
              items: const [
                DropdownMenuItem(
                  value: InstallmentExcessBehavior.last,
                  child: Text('ترحيل الزيادة لآخر قسط'),
                ),
                DropdownMenuItem(
                  value: InstallmentExcessBehavior.next,
                  child: Text('خصم من القسط التالي مباشرة'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  _saveAutoSettings(_autoSettings.copyWith(excessBehavior: v));
                }
              },
            ),
            const SizedBox(height: 10),
            _buildDropdownSetting<InstallmentUnderpaymentBehavior>(
              key: const Key('auto_underpayment_behavior_dropdown'),
              title: 'عند دفع مبلغ أقل من قيمة القسط (العجز / الباقي)',
              subtitle: switch (_autoSettings.underpaymentBehavior) {
                InstallmentUnderpaymentBehavior.keepOpen =>
                  'تلقائياً: يبقى القسط مفتوحاً بالمتبقي دون ترحيل',
                InstallmentUnderpaymentBehavior.mergeSmallRemainder =>
                  'تلقائياً: يُقفل القسط ويُرحّل الباقي لآخر قسط إذا كان ضمن حد الباقي الصغير',
                InstallmentUnderpaymentBehavior.alwaysMergeToLast =>
                  'تلقائياً: يُقفل القسط ويُرحّل أي باقٍ لآخر قسط دائماً',
              },
              value: _autoSettings.underpaymentBehavior,
              items: const [
                DropdownMenuItem(
                  value: InstallmentUnderpaymentBehavior.keepOpen,
                  child: Text('إبقاء القسط مفتوحاً بالمتبقي'),
                ),
                DropdownMenuItem(
                  value: InstallmentUnderpaymentBehavior.mergeSmallRemainder,
                  child: Text('ترحيل الباقي الصغير تلقائياً لآخر قسط'),
                ),
                DropdownMenuItem(
                  value: InstallmentUnderpaymentBehavior.alwaysMergeToLast,
                  child: Text('ترحيل أي متبقي لآخر قسط دائماً'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  _saveAutoSettings(
                    _autoSettings.copyWith(underpaymentBehavior: v),
                  );
                }
              },
            ),
            const SizedBox(height: 10),
            _buildDropdownSetting<InstallmentUnderpaymentDestination>(
              key: const Key('auto_underpayment_destination_dropdown'),
              title: 'وجهة ترحيل النقص / الفكة',
              subtitle: _autoSettings.underpaymentDestination ==
                      InstallmentUnderpaymentDestination.next
                  ? 'عند ترحيل متبقي القسط الناقص، يُضاف مباشرة على القسط التالي'
                  : 'عند ترحيل متبقي القسط الناقص، يُضاف على آخر قسط في العقد',
              value: _autoSettings.underpaymentDestination,
              items: const [
                DropdownMenuItem(
                  value: InstallmentUnderpaymentDestination.last,
                  child: Text('لآخر قسط'),
                ),
                DropdownMenuItem(
                  value: InstallmentUnderpaymentDestination.next,
                  child: Text('للقسط التالي مباشرة'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  _saveAutoSettings(
                    _autoSettings.copyWith(underpaymentDestination: v),
                  );
                }
              },
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'حد الباقي الصغير للترحيل التلقائي (ج.م)',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
                      Text(
                        'المبالغ التي لا تتجاوز هذا الحد تُقفل وتُرحّل تلقائياً في وضع الباقي الصغير',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 110,
                  child: TextField(
                    key: const Key('auto_small_remainder_threshold_field'),
                    controller: _thresholdCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      suffixText: 'ج.م',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (val) {
                      const ar = '٠١٢٣٤٥٦٧٨٩';
                      const fa = '۰۱۲۳۴۵۶۷۸۹';
                      final buf = StringBuffer();
                      for (final ch in val.trim().split('')) {
                        final ai = ar.indexOf(ch);
                        if (ai >= 0) {
                          buf.write(ai);
                          continue;
                        }
                        final fi = fa.indexOf(ch);
                        if (fi >= 0) {
                          buf.write(fi);
                          continue;
                        }
                        buf.write(ch);
                      }
                      final normalized = buf
                          .toString()
                          .replaceAll('٫', '.')
                          .replaceAll(',', '.');
                      final egp = double.tryParse(normalized);
                      if (egp != null && egp >= 0) {
                        _saveAutoSettings(
                          _autoSettings.copyWith(
                            smallRemainderThresholdPiasters: (egp * 100).round(),
                          ),
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _buildDropdownSetting<InstallmentWaiverBehavior>(
              key: const Key('auto_waiver_behavior_dropdown'),
              title: 'أسلوب خصم السماح / جبر الكسور',
              subtitle: _autoSettings.waiverBehavior ==
                      InstallmentWaiverBehavior.fromLast
                  ? 'تلقائياً: يُخصم السماح من آخر قسط للخلف'
                  : 'تلقائياً: يُوزّع السماح بالتساوي على الأقساط المتبقية',
              value: _autoSettings.waiverBehavior,
              items: const [
                DropdownMenuItem(
                  value: InstallmentWaiverBehavior.distribute,
                  child: Text('توزيع على الأقساط المتبقية'),
                ),
                DropdownMenuItem(
                  value: InstallmentWaiverBehavior.fromLast,
                  child: Text('خصم من آخر قسط للخلف'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  _saveAutoSettings(_autoSettings.copyWith(waiverBehavior: v));
                }
              },
            ),
            const SizedBox(height: 10),
            _buildDropdownSetting<String>(
              key: const Key('auto_default_list_sort_dropdown'),
              title: 'الترتيب الافتراضي لقائمة الأقساط',
              subtitle: 'يُطبّق تلقائياً عند فتح شاشة الأقساط مع إمكانية تغييره يدوياً',
              value: _autoSettings.defaultListSort,
              items: const [
                DropdownMenuItem(
                  value: 'default',
                  child: Text('الترتيب الافتراضي'),
                ),
                DropdownMenuItem(
                  value: 'most_overdue',
                  child: Text('الأكثر تأخيراً أولاً'),
                ),
                DropdownMenuItem(
                  value: 'soonest_due',
                  child: Text('الأقرب استحقاقاً أولاً'),
                ),
                DropdownMenuItem(
                  value: 'highest_remaining',
                  child: Text('الأعلى متبقياً أولاً'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  _saveAutoSettings(_autoSettings.copyWith(defaultListSort: v));
                }
              },
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              key: const Key('auto_whatsapp_receipt_toggle'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'إرسال إيصال واتساب تلقائياً بعد تسجيل الدفعة',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: const Text(
                'عند التفعيل، يفتح رابط إيصال الواتساب تلقائياً بعد حفظ الدفعة إن توفر رقم للعميل',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              activeThumbColor: AppColors.secondary,
              activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _autoSettings.autoOpenWhatsAppReceiptAfterPayment,
              onChanged: (v) {
                _saveAutoSettings(
                  _autoSettings.copyWith(
                    autoOpenWhatsAppReceiptAfterPayment: v,
                  ),
                );
              },
            ),
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.tonalIcon(
                key: const Key('apply_auto_policy_existing_btn'),
                onPressed: _applyingPolicy ? null : _applyAutomationPolicyToExisting,
                icon: _applyingPolicy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high_rounded, size: 18),
                label: const Text('تطبيق الترحيل التلقائي على العقود الحالية'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDropdownSetting<T>({
    Key? key,
    required String title,
    required String subtitle,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                ),
              ),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        DropdownButton<T>(
          key: key,
          value: value,
          items: items,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Future<void> _showSetPinDialog(BuildContext context) async {
    final controller = TextEditingController();
    final uid = _userId(context);
    final pinSvc = getIt<ManagerPinService>();
    await showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(_pinSet ? 'تغيير الرقم السري' : 'تعيين الرقم السري'),
        content: TextField(
          controller: controller,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'الرقم السري الجديد'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (controller.text.isNotEmpty) {
                final res = await pinSvc.setPin(
                  pin: controller.text,
                  userId: uid,
                );
                res.fold(
                  (f) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(f.message),
                          backgroundColor: AppColors.error,
                        ),
                      );
                    }
                  },
                  (_) {
                    if (mounted) {
                      setState(() => _pinSet = true);
                    }
                  },
                );
              }
              if (dialogCtx.mounted) {
                Navigator.of(dialogCtx).pop();
              }
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ─── Credit Sales Settings Section ───
class _CreditSalesSettingsSection extends StatefulWidget {
  final String userId;

  const _CreditSalesSettingsSection({required this.userId});

  @override
  State<_CreditSalesSettingsSection> createState() =>
      _CreditSalesSettingsSectionState();
}

class _CreditSalesSettingsSectionState
    extends State<_CreditSalesSettingsSection> {
  bool _loading = true;
  bool _creditPinRequired = false;
  bool _pinSet = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pinSvc = getIt<ManagerPinService>();
    final creditPin = await pinSvc.isCreditPinRequired();
    final pinSet = await pinSvc.isPinSet();
    if (mounted) {
      setState(() {
        _creditPinRequired = creditPin;
        _pinSet = pinSet;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Card(
        key: const Key('credit_settings_section'),
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: AppColors.outlineVariant),
        ),
        child: const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    final pinSvc = getIt<ManagerPinService>();
    final state = context.watch<SettingsCubit>().state;
    final creditEnabled = state.creditPaymentEnabled;

    return Card(
      key: const Key('credit_settings_section'),
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            SwitchListTile(
              key: const Key('credit_sales_enabled_toggle'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'تفعيل الدفع الآجل في الكاشير (نقطة البيع)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: const Text(
                'إظهار طريقة الدفع "آجل" في شاشة البيع، مع تسجيل الفواتير في ذمة العميل',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: creditEnabled,
              onChanged: (v) async {
                final err = await context
                    .read<SettingsCubit>()
                    .setPaymentMethod('payment.credit', v, widget.userId);
                if (err != null && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(err),
                      backgroundColor: AppColors.error,
                    ),
                  );
                }
              },
            ),
            Divider(height: 16, color: AppColors.outlineVariant),
            SwitchListTile(
              key: const Key('credit_sales_pin_required_toggle'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'طلب الرقم السري للمدير عند البيع الآجل',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: const Text(
                'طلب موافقة وتأكيد المدير برقم الـ PIN عند إتمام أي عملية بيع بالآجل',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              activeThumbColor: AppColors.secondary, activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _creditPinRequired,
              onChanged: (v) async {
                await pinSvc.setCreditPinRequired(
                  required: v,
                  userId: widget.userId,
                );
                if (mounted) {
                  setState(() => _creditPinRequired = v);
                }
              },
            ),
            Divider(height: 16, color: AppColors.outlineVariant),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: _creditPinRequired,
              title: const Text(
                'الرقم السري للمدير (Manager PIN) للآجل',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: Text(
                !_creditPinRequired
                    ? 'معطّل حالياً في البيع الآجل — لن يُطلب الرقم السري'
                    : (_pinSet ? 'الرقم السري مُعيَّن' : 'لم يتم تعيين الرقم السري بعد'),
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              trailing: OutlinedButton(
                onPressed: _creditPinRequired ? () => _showSetPinDialog(context) : null,
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: AppColors.primary),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Text(_pinSet ? 'تغيير' : 'تعيين'),
              ),
            ),
            Divider(height: 16, color: AppColors.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'ملاحظة: يمكن للمدير تحديد "الحد الأقصى للآجل (الائتماني)" لكل عميل من شاشة سجل العملاء. في حال تجاوز العميل للحد الائتماني، يلزم النظام إدخال الرقم السري للمدير للموافقة على الاستثناء.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFF64748B),
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSetPinDialog(BuildContext context) async {
    final controller = TextEditingController();
    final uid = widget.userId;
    final pinSvc = getIt<ManagerPinService>();
    await showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(_pinSet ? 'تغيير الرقم السري' : 'تعيين الرقم السري'),
        content: TextField(
          controller: controller,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'الرقم السري الجديد'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (controller.text.isNotEmpty) {
                final res = await pinSvc.setPin(
                  pin: controller.text,
                  userId: uid,
                );
                res.fold(
                  (f) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(f.message),
                          backgroundColor: AppColors.error,
                        ),
                      );
                    }
                  },
                  (_) {
                    if (mounted) {
                      setState(() => _pinSet = true);
                    }
                  },
                );
              }
              if (dialogCtx.mounted) {
                Navigator.of(dialogCtx).pop();
              }
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ─── Branding Settings Card ───
class _BrandingSettingsCard extends StatefulWidget {
  final String userId;

  const _BrandingSettingsCard({required this.userId});

  @override
  State<_BrandingSettingsCard> createState() => _BrandingSettingsCardState();
}

class _BrandingSettingsCardState extends State<_BrandingSettingsCard> {
  late TextEditingController _nameCtrl;
  late TextEditingController _primaryHexCtrl;
  late TextEditingController _secondaryHexCtrl;
  late Color _selectedPrimary;
  late Color _selectedSecondary;
  late String _selectedFontFamily;
  late double _selectedFontScale;
  bool _saving = false;
  bool _showHotkeyStrip = true;

  @override
  void initState() {
    super.initState();
    final cur = AppBranding.current;
    _showHotkeyStrip = HotkeyStripService.current;
    _nameCtrl = TextEditingController(text: cur.appName);
    _selectedPrimary = cur.primaryColor;
    _selectedSecondary = cur.secondaryColor;
    _selectedFontFamily = cur.fontFamily;
    _selectedFontScale = cur.fontScale;
    _primaryHexCtrl = TextEditingController(
      text: '#${AppBranding.colorToHex(cur.primaryColor).substring(2)}',
    );
    _secondaryHexCtrl = TextEditingController(
      text: '#${AppBranding.colorToHex(cur.secondaryColor).substring(2)}',
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _primaryHexCtrl.dispose();
    _secondaryHexCtrl.dispose();
    super.dispose();
  }

  void _selectPreset(AppColorPreset preset) {
    setState(() {
      _selectedPrimary = preset.primary;
      _selectedSecondary = preset.secondary;
      _primaryHexCtrl.text =
          '#${AppBranding.colorToHex(preset.primary).substring(2)}';
      _secondaryHexCtrl.text =
          '#${AppBranding.colorToHex(preset.secondary).substring(2)}';
    });
  }

  Future<void> _saveBranding() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('يرجى إدخال اسم النظام / المحل'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      await AppBranding.save(
        getIt<FeatureGate>(),
        appName: name,
        primaryColor: _selectedPrimary,
        secondaryColor: _selectedSecondary,
        fontFamily: _selectedFontFamily,
        fontScale: _selectedFontScale,
        userId: widget.userId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.green.shade800,
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                'تم حفظ وتطبيق هوية وألوان "$name" بنجاح',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('حدث خطأ أثناء الحفظ: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetDefaults() async {
    setState(() => _saving = true);
    try {
      await AppBranding.resetToDefaults(
        getIt<FeatureGate>(),
        userId: widget.userId,
      );
      if (!mounted) return;
      final def = AppBrandingConfig.defaults;
      setState(() {
        _nameCtrl.text = def.appName;
        _selectedPrimary = def.primaryColor;
        _selectedSecondary = def.secondaryColor;
        _selectedFontFamily = def.fontFamily;
        _selectedFontScale = def.fontScale;
        _primaryHexCtrl.text =
            '#${AppBranding.colorToHex(def.primaryColor).substring(2)}';
        _secondaryHexCtrl.text =
            '#${AppBranding.colorToHex(def.secondaryColor).substring(2)}';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم استعادة الاسم والألوان الافتراضية للنظام'),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildFontFamilyCapsule(String family, String label) {
    final isSelected =
        _selectedFontFamily.toLowerCase() == family.toLowerCase();
    return InkWell(
      key: Key('font_family_capsule_$family'),
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        setState(() {
          _selectedFontFamily = family;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected
              ? _selectedPrimary.withValues(alpha: 0.1)
              : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? _selectedPrimary : AppColors.outlineVariant,
            width: isSelected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSelected) ...[
              Icon(Icons.check, size: 14, color: _selectedPrimary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: AppTheme.getTextStyle(
                fontFamily: family,
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? _selectedPrimary : const Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFontScaleCapsule(double scale, String label) {
    final isSelected = (_selectedFontScale - scale).abs() < 0.01;
    final scaleKey = (scale * 100).round().toString();
    return InkWell(
      key: Key('font_scale_capsule_$scaleKey'),
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        setState(() {
          _selectedFontScale = scale;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected
              ? _selectedPrimary.withValues(alpha: 0.1)
              : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? _selectedPrimary : AppColors.outlineVariant,
            width: isSelected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSelected) ...[
              Icon(Icons.check, size: 14, color: _selectedPrimary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? _selectedPrimary : const Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. System / Store Name
            TextField(
              key: const Key('branding_app_name_field'),
              controller: _nameCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'اسم النظام / المتجر',
                hintText: 'مثال: متجر بيعة',
                prefixIcon: Icon(Icons.storefront_rounded, color: _selectedPrimary),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 20),

            // 2. Curated Theme Color Presets
            const Text(
              'اختر قالباً لونياً للهوية:',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: AppBranding.presets.map((preset) {
                final isSelected =
                    _selectedPrimary.toARGB32() == preset.primary.toARGB32() &&
                        _selectedSecondary.toARGB32() == preset.secondary.toARGB32();
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _selectPreset(preset),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? preset.primary.withValues(alpha: 0.08)
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? preset.primary
                            : AppColors.outlineVariant,
                        width: isSelected ? 1.8 : 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: preset.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                          child: isSelected
                              ? const Icon(Icons.check, color: Colors.white, size: 13)
                              : null,
                        ),
                        const SizedBox(width: 4),
                        Container(
                          width: 15,
                          height: 15,
                          decoration: BoxDecoration(
                            color: preset.secondary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          preset.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight:
                                isSelected ? FontWeight.bold : FontWeight.w500,
                            color: const Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),

            // 3. Custom Hex Color Inputs
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('branding_primary_hex_field'),
                    controller: _primaryHexCtrl,
                    decoration: InputDecoration(
                      labelText: 'كود اللون الأساسي',
                      hintText: '#340588',
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(10),
                        child: CircleAvatar(
                          radius: 10,
                          backgroundColor: _selectedPrimary,
                        ),
                      ),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (val) {
                      final parsed = AppBranding.parseHexColor(val);
                      if (parsed != null) {
                        setState(() => _selectedPrimary = parsed);
                      }
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const Key('branding_secondary_hex_field'),
                    controller: _secondaryHexCtrl,
                    decoration: InputDecoration(
                      labelText: 'كود اللون الثانوي',
                      hintText: '#4B2A9E',
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(10),
                        child: CircleAvatar(
                          radius: 10,
                          backgroundColor: _selectedSecondary,
                        ),
                      ),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (val) {
                      final parsed = AppBranding.parseHexColor(val);
                      if (parsed != null) {
                        setState(() => _selectedSecondary = parsed);
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // 4. Live Preview Banner
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: _selectedPrimary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.storefront_rounded, color: Colors.white, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _nameCtrl.text.trim().isEmpty
                          ? AppBrandingConfig.defaults.appName
                          : _nameCtrl.text.trim(),
                      style: AppTheme.getTextStyle(
                        fontFamily: _selectedFontFamily,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: _selectedSecondary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'معاينة المظهر',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Divider(height: 1, color: AppColors.outlineVariant),
            const SizedBox(height: 16),

            // Typography & Font Scale Section (Addendum 30.8)
            const Text(
              'نوع وحجم الخط (Typography & Text Scale):',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 10),

            // 1. Font Family Capsules
            const Text(
              'نوع الخط:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildFontFamilyCapsule('Cairo', 'Cairo (الافتراضي)'),
                _buildFontFamilyCapsule('Almarai', 'Almarai (المراعي)'),
                _buildFontFamilyCapsule('Tajawal', 'Tajawal (تجوال)'),
                _buildFontFamilyCapsule('Alexandria', 'Alexandria (الإسكندرية)'),
              ],
            ),
            const SizedBox(height: 14),

            // 2. Font Scale Capsules
            const Text(
              'حجم الخط والعرض في النظام:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildFontScaleCapsule(0.85, '85% مدمج'),
                _buildFontScaleCapsule(1.0, '100% قياسي'),
                _buildFontScaleCapsule(1.15, '115% مريح'),
                _buildFontScaleCapsule(1.30, '130% كبير'),
              ],
            ),
            const SizedBox(height: 14),

            // 3. Live Text Preview Box
            Container(
              key: const Key('typography_live_preview_box'),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.text_fields_rounded, size: 16, color: _selectedPrimary),
                      const SizedBox(width: 6),
                      Text(
                        'صندوق المعاينة الحية للخط: [$_selectedFontFamily - ${(_selectedFontScale * 100).round()}%]',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: _selectedPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'نظام بيعة لإدارة المبيعات والمطاعم - 1234567890',
                    key: const Key('typography_live_preview_text'),
                    style: AppTheme.getTextStyle(
                      fontFamily: _selectedFontFamily,
                      fontSize: 14 * _selectedFontScale,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Divider(height: 1, color: AppColors.outlineVariant),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const Key('setting_show_hotkey_strip'),
              contentPadding: EdgeInsets.zero,
              title: const Text('إظهار شريط الاختصارات السفلي', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              subtitle: const Text('عرض شريط الاختصارات السريعة في أسفل الشاشة للكاشير والنظام (Hotkey Footer)', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              activeThumbColor: AppColors.secondary,
              activeTrackColor: AppColors.secondary.withValues(alpha: 0.38),
              value: _showHotkeyStrip,
              onChanged: (v) async {
                setState(() => _showHotkeyStrip = v);
                final gate = getIt<FeatureGate>();
                await HotkeyStripService.setVisible(gate, v, userId: widget.userId);
              },
            ),
            const SizedBox(height: 16),

            // 5. Action Buttons
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _saving ? null : _resetDefaults,
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  label: const Text('استعادة الافتراضي'),
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                ElevatedButton.icon(
                  key: const Key('branding_save_button'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _selectedPrimary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _saving ? null : _saveBranding,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.palette_rounded, size: 18),
                  label: const Text('حفظ وتطبيق الهوية والألوان'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Receipt Customizer Settings Card ───
class _ReceiptCustomizerSettingsCard extends StatelessWidget {
  final String userId;

  const _ReceiptCustomizerSettingsCard({required this.userId});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ReceiptConfig>(
      valueListenable: ReceiptSettingsService.notifier,
      builder: (context, cfg, _) {
        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.receipt_long_rounded,
                    color: AppColors.primary,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'الفاتورة الحرارية: ${cfg.storeName}',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'مقاس: ${cfg.paperWidthMm} مم | هاتف: ${cfg.storePhone} | عنوان: ${cfg.storeAddress}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF64748B),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ReceiptCustomizerScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('تخصيص الفاتورة'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ─── Barcode Customizer Settings Card ───
class _BarcodeCustomizerSettingsCard extends StatelessWidget {
  final String userId;

  const _BarcodeCustomizerSettingsCard({required this.userId});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<BarcodeConfig>(
      valueListenable: BarcodeSettingsService.notifier,
      builder: (context, cfg, _) {
        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.qr_code_2_rounded,
                    color: AppColors.primary,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ملصقات الباركود والأسعار: ${cfg.storeName}',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'المقاس: ${cfg.selectedSize.name} | السعر: ${cfg.showPrice ? "مفعل" : "معطل"} | المقاس واللون: ${cfg.showColorAndSize ? "مفعل" : "معطل"}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF64748B),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const BarcodeCustomizerScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('تخصيص ملصق الباركود'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ─── Sector Mode Settings Card ───
class _SectorModeSettingsCard extends StatelessWidget {
  final String userId;

  const _SectorModeSettingsCard({required this.userId});

  Future<void> _syncSectorActivities(String mode) async {
    if (!getIt.isRegistered<ActivitySettingsService>()) return;
    final activityService = getIt<ActivitySettingsService>();
    final gate = getIt.isRegistered<FeatureGate>() ? getIt<FeatureGate>() : null;

    if (gate != null) {
      if (mode == RetailSector.hospitality) {
        await StorePresetsEngine.applyPreset(
          preset: StorePreset.hospitality,
          featureGate: gate,
          activityService: activityService,
          userId: userId,
        );
        return;
      }
      if (mode == RetailSector.apparel) {
        await StorePresetsEngine.applyPreset(
          preset: StorePreset.fashion,
          featureGate: gate,
          activityService: activityService,
          userId: userId,
        );
        return;
      }
      if (mode == RetailSector.supermarket) {
        await StorePresetsEngine.applyPreset(
          preset: StorePreset.grocery,
          featureGate: gate,
          activityService: activityService,
          userId: userId,
        );
        return;
      }
    }

    final targetActivity = mode == RetailSector.supermarket
        ? ActivityType.supermarketGroceries
        : (mode == RetailSector.houseware
            ? ActivityType.general
            : ActivityType.clothing);
    await activityService.setActivityEnabled(
      targetActivity,
      true,
      userId: userId,
      allowSectorSwitch: true,
    );
    if (mode == RetailSector.houseware) {
      await activityService.setActivityEnabled(
        ActivityType.homeLiving,
        true,
        userId: userId,
        allowSectorSwitch: true,
      );
    }
    await activityService.setActivityEnabled(
      ActivityType.restaurantsCafes,
      false,
      userId: userId,
    );
  }

  Future<void> _selectSectorMode(
    BuildContext context, {
    required String targetMode,
    required String title,
    bool showSuccessToast = true,
  }) async {
    final err = await context
        .read<SettingsCubit>()
        .setSectorMode(targetMode, userId);
    if (err == null) {
      await _syncSectorActivities(targetMode);
    }
    if (!context.mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(err),
          backgroundColor: AppColors.error,
        ),
      );
    } else if (showSuccessToast) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تم تفعيل نمط: $title بنجاح'),
          backgroundColor: Colors.green.shade800,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) {
        final currentMode = state.sectorMode;

        final options = [
          (
            key: RetailSector.apparel,
            title: RetailSector.getLabel(RetailSector.apparel),
            desc: RetailSector.getDescription(RetailSector.apparel),
            icon: Icons.checkroom_rounded,
            color: const Color(0xFF6A1B9A),
          ),
          (
            key: RetailSector.supermarket,
            title: RetailSector.getLabel(RetailSector.supermarket),
            desc: RetailSector.getDescription(RetailSector.supermarket),
            icon: Icons.shopping_cart_rounded,
            color: const Color(0xFF2E7D32),
          ),
          (
            key: RetailSector.houseware,
            title: RetailSector.getLabel(RetailSector.houseware),
            desc: RetailSector.getDescription(RetailSector.houseware),
            icon: Icons.kitchen_rounded,
            color: const Color(0xFFE65100),
          ),
          (
            key: RetailSector.hospitality,
            title: RetailSector.getLabel(RetailSector.hospitality),
            desc: RetailSector.getDescription(RetailSector.hospitality),
            icon: Icons.restaurant_menu_rounded,
            color: const Color(0xFFC2185B),
          ),
        ];

        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.storefront_rounded,
                        color: AppColors.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'تخصيص نمط النظام لنشاط المحل',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'اختر نوع نشاط متجرك لتكييف شاشات إضافة المنتجات والكاشير وسلوك الماسح الضوئي تلقائياً.',
                  style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                ),
                const SizedBox(height: 16),
                for (final opt in options) ...[
                  InkWell(
                    key: Key('sector_tile_${opt.key}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      if (currentMode == opt.key) return;
                      await _selectSectorMode(
                        context,
                        targetMode: opt.key,
                        title: opt.title,
                      );
                    },
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: currentMode == opt.key
                            ? opt.color.withValues(alpha: 0.06)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: currentMode == opt.key
                              ? opt.color
                              : AppColors.outlineVariant,
                          width: currentMode == opt.key ? 1.8 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: currentMode == opt.key
                                  ? opt.color
                                  : const Color(0xFFE2E8F0),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              opt.icon,
                              color: currentMode == opt.key
                                  ? Colors.white
                                  : const Color(0xFF64748B),
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    Text(
                                      opt.title,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                        color: currentMode == opt.key
                                            ? opt.color
                                            : const Color(0xFF0F172A),
                                      ),
                                    ),
                                    if (currentMode == opt.key)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: opt.color,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          'النشط حالياً',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  opt.desc,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Color(0xFF64748B),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // ignore: deprecated_member_use
                          Radio<String>(
                            value: opt.key,
                            // ignore: deprecated_member_use
                            groupValue: currentMode,
                            activeColor: opt.color,
                            // ignore: deprecated_member_use
                            onChanged: (_) => _selectSectorMode(
                              context,
                              targetMode: opt.key,
                              title: opt.title,
                              showSuccessToast: false,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

// ─── Pure Hospitality Isolation Switch Card ───
class _PureHospitalityIsolationCard extends StatelessWidget {
  final String userId;

  const _PureHospitalityIsolationCard({required this.userId});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) {
        final isIsolated = RetailSector.isHospitalityMode(state.sectorMode);

        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: isIsolated
              ? const Color(0xFFC2185B).withValues(alpha: 0.05)
              : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isIsolated
                  ? const Color(0xFFC2185B).withValues(alpha: 0.5)
                  : AppColors.outlineVariant,
              width: isIsolated ? 1.5 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isIsolated
                        ? const Color(0xFFC2185B)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.restaurant_rounded,
                    color: isIsolated ? Colors.white : const Color(0xFF64748B),
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Flexible(
                            child: Text(
                              'تفعيل نمط المطاعم والكافيهات الحصري (العزل التشغيلي التام)',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14.5,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ),
                          if (isIsolated) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFC2185B).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                'مفعّل',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFC2185B),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'عند التفعيل، يتم إخفاء كل ما يخص الملابس والأحذية (مقاسات S/M/L، ملصقات الباركود، والتقسيط)، وتخصيص الكاشير للصالة والتيك أواي وبون المطبخ.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF64748B),
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Switch(
                  key: const Key('setting_pure_hospitality_isolation'),
                  value: isIsolated,
                  activeThumbColor: const Color(0xFFC2185B),
                  activeTrackColor: const Color(0xFFC2185B).withValues(alpha: 0.4),
                  onChanged: (val) async {
                    final targetMode =
                        val ? RetailSector.hospitality : RetailSector.apparel;
                    final settingsCubit = context.read<SettingsCubit>();
                    await settingsCubit.setSectorMode(targetMode, userId);
                    if (getIt.isRegistered<ActivitySettingsService>()) {
                      final activityService = getIt<ActivitySettingsService>();
                      if (val) {
                        if (getIt.isRegistered<FeatureGate>()) {
                          await StorePresetsEngine.applyPreset(
                            preset: StorePreset.hospitality,
                            featureGate: getIt<FeatureGate>(),
                            activityService: activityService,
                            userId: userId,
                          );
                        } else {
                          await activityService.setActivityEnabled(
                            ActivityType.restaurantsCafes,
                            true,
                            userId: userId,
                          );
                        }
                      } else {
                        // Enable clothing first so disabling restaurantsCafes never violates min-1 activity guard.
                        await activityService.setActivityEnabled(
                          ActivityType.clothing,
                          true,
                          userId: userId,
                          allowSectorSwitch: true,
                        );
                        await activityService.setActivityEnabled(
                          ActivityType.restaurantsCafes,
                          false,
                          userId: userId,
                        );
                      }
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ─── Activities Master Settings Card ───
class _ActivitiesMasterSettingsCard extends StatefulWidget {
  final String userId;

  const _ActivitiesMasterSettingsCard({required this.userId});

  @override
  State<_ActivitiesMasterSettingsCard> createState() => _ActivitiesMasterSettingsCardState();
}

class _ActivitiesMasterSettingsCardState extends State<_ActivitiesMasterSettingsCard> {
  final _activityService = getIt<ActivitySettingsService>();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ActivityType>>(
      stream: _activityService.watchEnabledActivities(),
      builder: (context, snapshot) {
        final enabledActivities = snapshot.data ?? [ActivityType.clothing];

        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppColors.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.storefront_rounded, color: AppColors.primary, size: 20),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'أقسام المنتجات والأنشطة المتوفرة بالمحل',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14.5,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'تفعيل أو إيقاف الأقسام يحدّث فورياً تبويبات الكاشير ونماذج إضافة المنتجات',
                            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('activities_select_all_btn'),
                          icon: const Icon(Icons.select_all_rounded, size: 16),
                          label: const Text(
                            'تحديد الكل',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.primary,
                            side: BorderSide(color: AppColors.primary.withValues(alpha: 0.4)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () async {
                            await _activityService.setAllActivities(true, userId: widget.userId);
                          },
                        ),
                        OutlinedButton.icon(
                          key: const Key('activities_deselect_all_btn'),
                          icon: const Icon(Icons.deselect_rounded, size: 16),
                          label: const Text(
                            'إلغاء التحديد',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF64748B),
                            side: BorderSide(color: AppColors.outlineVariant),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () async {
                            await _activityService.setAllActivities(false, userId: widget.userId);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
                Divider(height: 24, color: AppColors.outlineVariant),

                // Smart Store Presets Bar
                _buildPresetsSection(enabledActivities),
                const SizedBox(height: 20),

                // 6 Sectors with Checkbox Matrix
                for (final sector in ActivitySector.values) ...[
                  _buildSectorSection(
                    sector: sector,
                    enabledActivities: enabledActivities,
                  ),
                  if (sector != ActivitySector.values.last)
                    const SizedBox(height: 16),
                ],

                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: Color(0xFF64748B)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'قاعدة الأمان التجاري: يلزم النظام الإبقاء على قسم تجاري واحد مفعل على الأقل لضمان استقرار العمل.',
                          style: TextStyle(fontSize: 11.5, color: Color(0xFF475569)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    key: const Key('save_store_activity_settings_btn'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.success,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      elevation: 1,
                    ),
                    onPressed: () async {
                      try {
                        final activePreset = StorePreset.detect(enabledActivities.toSet());
                        await StorePresetsEngine.applyPreset(
                          preset: activePreset,
                          featureGate: getIt<FeatureGate>(),
                          activityService: _activityService,
                          userId: widget.userId,
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Row(
                                children: [
                                  Icon(Icons.check_circle_rounded, color: Colors.white),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'تم حفظ وتطبيق نشاط المتجر بنجاح وتحديث الكاشير والمنتجات فورياً',
                                      style: TextStyle(
                                        fontFamily: 'Cairo',
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              backgroundColor: AppColors.success,
                              behavior: SnackBarBehavior.floating,
                              duration: Duration(seconds: 3),
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(e.toString().replaceAll('Exception: ', '')),
                              backgroundColor: AppColors.error,
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.save_rounded, size: 18),
                    label: const Text(
                      'حفظ وتطبيق إعدادات نشاط المتجر',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPresetsSection(List<ActivityType> enabledActivities) {
    final activePreset = StorePreset.detect(enabledActivities.toSet());

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 16, color: AppColors.primary),
                  const SizedBox(width: 8),
                  const Text(
                    'القوالب التجارية الجاهزة (تجهيز المتجر بنقرة واحدة):',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'القالب الحالي: ${activePreset.title}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'اختر نوع نشاط محلك لتجهيز وتفعيل الأقسام المناسبة وإعداداتها فوراً، أو عدّل الأنشطة يدوياً من المصفوفة بالأسفل.',
            style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final preset in StorePreset.values) ...[
                  _buildPresetCard(
                    preset: preset,
                    isActive: activePreset == preset,
                  ),
                  if (preset != StorePreset.values.last)
                    const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetCard({
    required StorePreset preset,
    required bool isActive,
  }) {
    return InkWell(
      key: Key('store_preset_${preset.code}'),
      onTap: () async {
        try {
          final gate = getIt<FeatureGate>();
          final unlocked = await ManagerAuthHelper.ensureSuperAdminUnlocked(
            context,
            gate: gate,
            actionLabel: 'تبديل قطاع النشاط',
          );
          if (!unlocked || !mounted) return;
          await StorePresetsEngine.applyPreset(
            preset: preset,
            featureGate: gate,
            activityService: _activityService,
            userId: widget.userId,
          );
          if (mounted) {
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('تم تطبيق قالب ${preset.title} بنجاح!'),
                backgroundColor: AppColors.primary,
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(e.toString().replaceAll('Exception: ', '')),
                backgroundColor: AppColors.error,
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
      },
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isActive ? AppColors.primary.withValues(alpha: 0.08) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isActive ? AppColors.primary : AppColors.outlineVariant,
            width: isActive ? 1.6 : 1.0,
          ),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: isActive ? AppColors.primary : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                preset.icon,
                size: 16,
                color: isActive ? Colors.white : const Color(0xFF475569),
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      preset.title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: isActive ? FontWeight.bold : FontWeight.w600,
                        color: isActive ? AppColors.primary : const Color(0xFF0F172A),
                      ),
                    ),
                    if (isActive) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'نشط',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  preset.description,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: isActive ? AppColors.primary.withValues(alpha: 0.8) : const Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectorSection({
    required ActivitySector sector,
    required List<ActivityType> enabledActivities,
  }) {
    final sectorActivities = ActivityType.values.where((a) => a.sector == sector).toList();

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Sector Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
              border: Border(bottom: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.7))),
            ),
            child: Row(
              children: [
                Icon(sector.icon, size: 18, color: AppColors.primary),
                const SizedBox(width: 8),
                Text(
                  sector.label,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13.5,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const Spacer(),
                Text(
                  '${sectorActivities.where((a) => enabledActivities.contains(a)).length} من ${sectorActivities.length} مفعل',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          // Activities List with Checkboxes
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Column(
              children: [
                for (int i = 0; i < sectorActivities.length; i++) ...[
                  _buildActivityCheckboxRow(
                    act: sectorActivities[i],
                    isEnabled: enabledActivities.contains(sectorActivities[i]),
                  ),
                  if (i != sectorActivities.length - 1)
                    Divider(height: 1, color: AppColors.outlineVariant.withValues(alpha: 0.5)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActivityCheckboxRow({
    required ActivityType act,
    required bool isEnabled,
  }) {
    return InkWell(
      onTap: () => _toggleActivity(act, !isEnabled),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: isEnabled ? AppColors.primary.withValues(alpha: 0.08) : Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isEnabled ? AppColors.primary.withValues(alpha: 0.3) : AppColors.outlineVariant,
                ),
              ),
              child: Icon(
                act.icon,
                size: 17,
                color: isEnabled ? AppColors.primary : const Color(0xFF64748B),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    act.labelArabic,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isEnabled ? FontWeight.bold : FontWeight.w600,
                      color: isEnabled ? const Color(0xFF0F172A) : const Color(0xFF475569),
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _activityDescription(act),
                    style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                  ),
                ],
              ),
            ),
            Checkbox(
              key: Key('activity_checkbox_${act.code}'),
              value: isEnabled,
              activeColor: AppColors.primary,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
              onChanged: (val) => _toggleActivity(act, val ?? false),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleActivity(ActivityType act, bool enable) async {
    try {
      await _activityService.setActivityEnabled(act, enable, userId: widget.userId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  static String _activityDescription(ActivityType type) {
    switch (type) {
      case ActivityType.clothing:
        return 'إدارة المقاسات والألوان ومصفوفة أصناف الملابس الجاهزة';
      case ActivityType.footwearBags:
        return 'مقاسات الأحذية، كولكشن الحقائب والجلديات ومستلزماتها';
      case ActivityType.accessoriesBeauty:
        return 'المجوهرات والإكسسوارات الفردية وقطع الزينة';
      case ActivityType.perfumesCosmetics:
        return 'مستحضرات التجميل، العطور، السعة بالمللي، وتواريخ الصلاحية';
      case ActivityType.watchesEyewear:
        return 'الساعات، النظارات الشمسية والطبية، وفترات الضمان';
      case ActivityType.electronicsMobiles:
        return 'الهواتف، الأجهزة الذكية، تتبع السيريال والـ IMEI والتقسيط';
      case ActivityType.homeLiving:
        return 'الأجهزة الكهربائية، الأدوات المنزلية، الموديلات وفترات الضمان';
      case ActivityType.supermarketGroceries:
        return 'المواد الغذائية، البقالة، باركود الميزان، وتواريخ الصلاحية';
      case ActivityType.spicesNuts:
        return 'العطارة، التوابل، المكسرات والياميش بالوزن (كيلو/جرام)';
      case ActivityType.sweetsBakery:
        return 'الحلويات الشرقية والغربية، المخبوزات والقطع الطازجة';
      case ActivityType.restaurantsCafes:
        return 'المطاعم والكافيهات، الصالة والتيك أواي والدليفري وبون المطبخ';
      case ActivityType.kidsToys:
        return 'ألعاب الأطفال، الهدايا، ومستلزمات المواليد والرضع';
      case ActivityType.pharmacySupplies:
        return 'الصيدليات، المستلزمات الطبية، الباتشات وتواريخ الصلاحية';
      case ActivityType.sportsFitness:
        return 'الملابس الرياضية، الأجهزة، المكملات الغذائية ومعدات الجيم';
      case ActivityType.bookstoreStationery:
        return 'الكتب، الأدوات المدرسية والمكتبية، الروايات والمطبوعات';
      case ActivityType.textilesDecor:
        return 'المفروشات، الستائر، أقمشة الديكور، ومقاييس الأمتار';
      case ActivityType.petShop:
        return 'أغذية ومستلزمات الحيوانات الأليفة، الأوزان والتطعيمات';
      case ActivityType.general:
        return 'الأصناف العامة والمتنوعة والمنتجات غير المصنفة بنشاط خاص';
    }
  }
}

// ─── Telegram Bot Settings Card ───
class _TelegramBotSettingsCard extends StatefulWidget {
  final String userId;

  const _TelegramBotSettingsCard({required this.userId});

  @override
  State<_TelegramBotSettingsCard> createState() => _TelegramBotSettingsCardState();
}

class _TelegramBotSettingsCardState extends State<_TelegramBotSettingsCard> {
  final _botService = getIt<TelegramBotService>();
  final _tokenController = TextEditingController();
  bool _isLoading = false;
  bool _testingConnection = false;
  String? _statusMessage;
  bool _isSuccessStatus = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    setState(() => _isLoading = true);
    final token = await _botService.getBotToken();
    if (mounted) {
      setState(() {
        _tokenController.text = token ?? '';
        _isLoading = false;
      });
    }
  }

  Future<void> _testAndSave() async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() {
        _statusMessage = 'يرجى إدخال توكن البوت';
        _isSuccessStatus = false;
      });
      return;
    }

    setState(() {
      _testingConnection = true;
      _statusMessage = null;
    });

    final res = await _botService.testBotToken(token);
    if (!mounted) return;

    res.fold(
      (err) {
        setState(() {
          _testingConnection = false;
          _statusMessage = 'فشل الاتصال: $err';
          _isSuccessStatus = false;
        });
      },
      (botData) async {
        final username = botData['username']?.toString() ?? '';
        final botName = botData['first_name']?.toString() ?? '';
        await _botService.saveBotToken(token, userId: widget.userId);
        if (username.isNotEmpty) {
          await _botService.saveBotUsername(username, userId: widget.userId);
        }
        if (mounted) {
          setState(() {
            _testingConnection = false;
            _statusMessage = 'تم الاتصال بنجاح بالبوت: $botName (@$username)';
            _isSuccessStatus = true;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('تم التحقق من البوت وحفظ الإعدادات بنجاح'),
              backgroundColor: AppColors.primary,
            ),
          );
        }
      },
    );
  }

  Future<void> _pullMessages() async {
    setState(() => _testingConnection = true);
    final res = await _botService.fetchNewMessages();
    if (!mounted) return;
    setState(() => _testingConnection = false);

    res.fold(
      (err) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err), backgroundColor: AppColors.error),
        );
      },
      (count) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(count > 0 ? 'تم سحب $count طلب جديد بنجاح' : 'صندوق الوارد محدث، لا توجد طلبات جديدة حالياً'),
            backgroundColor: AppColors.primary,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()));
    }

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.send_rounded, color: AppColors.primary, size: 20),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'مجمع وارد تيليجرام المجاني المباشر',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'استقبال حجوزات وطلبيات الزبائن مباشرة بدون وسطاء وبصفر تكلفة اشتراكات',
                        style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(height: 24, color: AppColors.outlineVariant),

            const Text(
              'توكن البوت (Telegram Bot Token) *',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
            ),
            const SizedBox(height: 6),
            TextFormField(
              controller: _tokenController,
              decoration: InputDecoration(
                hintText: '123456789:ABCdefGHIjklmNoPQRsTUVwxyZ',
                prefixIcon: const Icon(Icons.key_rounded, size: 18),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear_rounded, size: 18),
                  onPressed: () => _tokenController.clear(),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: AppColors.outlineVariant),
                ),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'احصل على التوكن مجاناً وبثوانٍ عبر مراسلة @BotFather داخل تطبيق تيليجرام وإنشاء بوت جديد.',
              style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
            ),

            if (_statusMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: _isSuccessStatus ? const Color(0xFFF0FDF4) : const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _isSuccessStatus ? const Color(0xFFBBF7D0) : const Color(0xFFFECACA),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _isSuccessStatus ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                      size: 18,
                      color: _isSuccessStatus ? const Color(0xFF16A34A) : const Color(0xFFDC2626),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusMessage!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _isSuccessStatus ? const Color(0xFF15803D) : const Color(0xFFB91C1C),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed: _testingConnection ? null : _testAndSave,
                  icon: _testingConnection
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.verified_outlined, size: 16),
                  label: const Text('تحقق من صحة البوت وحفظ'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _testingConnection ? null : _pullMessages,
                  icon: const Icon(Icons.sync_rounded, size: 16),
                  label: const Text('سحب الرسائل الجديدة الآن'),
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (_) => const TelegramInboxDialog(),
                    );
                  },
                  icon: const Icon(Icons.inbox_rounded, size: 16),
                  label: const Text('فتح صندوق وارد تيليجرام'),
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _UpdateChannelSettingsCard extends StatefulWidget {
  final String userId;

  const _UpdateChannelSettingsCard({required this.userId});

  @override
  State<_UpdateChannelSettingsCard> createState() =>
      _UpdateChannelSettingsCardState();
}

class _UpdateChannelSettingsCardState extends State<_UpdateChannelSettingsCard> {
  bool _isBeta = AppUpdateService.isBetaChannel;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final channel = await AppUpdateService.loadChannelFromStorage();
    if (!mounted) return;
    setState(() {
      _isBeta = channel == AppUpdateService.channelBeta;
      _loading = false;
    });
  }

  Future<void> _toggleBeta(bool enabled) async {
    final nextChannel = enabled
        ? AppUpdateService.channelBeta
        : AppUpdateService.channelStable;
    setState(() => _isBeta = enabled);
    AppUpdateService.activeChannel = nextChannel;
    if (getIt.isRegistered<FeatureGate>()) {
      await getIt<FeatureGate>().setMeta(
        AppUpdateService.updateChannelMetaKey,
        nextChannel,
        userId: widget.userId,
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          enabled
              ? 'تم تفعيل قناة التحديثات التجريبية (Beta) لهذا الجهاز فقط.'
              : 'تم التحويل إلى قناة التحديثات المستقرة الرسمية (Stable).',
        ),
        backgroundColor: enabled ? Colors.indigo : Colors.teal,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _isBeta ? Colors.indigo.shade200 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: SwitchListTile(
          key: const Key('beta_update_channel_switch'),
          contentPadding: EdgeInsets.zero,
          title: Row(
            children: [
              const Text(
                'استقبال التحديثات التجريبية (Beta)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: _isBeta
                      ? Colors.indigo.withValues(alpha: 0.12)
                      : Colors.teal.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _isBeta ? 'Beta' : 'Stable',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: _isBeta ? Colors.indigo : Colors.teal,
                  ),
                ),
              ),
            ],
          ),
          subtitle: const Text(
            'فعّل هذا الخيار على جهاز الاختبار فقط لتجربة التحديثات الجديدة قبل إطلاقها لبقية المحلات.',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          value: _isBeta,
          onChanged: _loading ? null : _toggleBeta,
        ),
      ),
    );
  }
}

class _AdminDangerZoneResetCard extends StatefulWidget {
  final String userId;

  const _AdminDangerZoneResetCard({required this.userId});

  @override
  State<_AdminDangerZoneResetCard> createState() => _AdminDangerZoneResetCardState();
}

class _AdminDangerZoneResetCardState extends State<_AdminDangerZoneResetCard> {
  bool _resetStock = false;
  bool _isProcessing = false;

  Future<void> _openPurgeConfirmation(
    BuildContext context, {
    bool isFullReset = false,
  }) async {
    final passwordCtrl = TextEditingController();
    final phraseCtrl = TextEditingController();
    String? localError;

    await showDialog<void>(
      context: context,
      barrierDismissible: !_isProcessing,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final isPhraseMatch = phraseCtrl.text.trim() == 'تصفير البيانات';
            final canSubmit = isPhraseMatch && passwordCtrl.text.isNotEmpty && !_isProcessing;

            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  const Icon(Icons.warning_rounded, color: AppColors.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isFullReset
                          ? 'تأكيد ضبط المصنع الشامل (مسح كل البيانات)'
                          : 'تأكيد تصفير البيانات التجريبية',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: SizedBox(
                  width: 480,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFCA5A5)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.shield_outlined, color: AppColors.error, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isFullReset
                                    ? 'تحذير نهائي: سيتم مسح جميع المنتجات، التصنيفات، العملاء، الموردين، الفواتير، الأقساط، العروض، والمستخدمين غير الآدمن بالكامل، وإعادة تشغيل البرنامج تلقائياً.'
                                    : 'تنبيه أمان صارم: سيتم تفريغ كافة المبيعات، الورديات، حركات الخزينة، والمصروفات التجريبية. سيتم الاحتفاظ بحسابات المستخدمين والأصناف والتصنيفات والعملاء والموردين، وسيُعاد تشغيل البرنامج لتحديث كل الشاشات.',
                                style: const TextStyle(fontSize: 12.5, color: Color(0xFF991B1B)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _resetStock
                            ? 'سيتم تصفير كميات المخزون للأصناف إلى (0) لبدء جرد فعلي جديد.'
                            : 'سيتم الإبقاء على كميات المخزون الحالية للأصناف دون تعديل.',
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        '1. أدخل كلمة مرور حساب الآدمن:',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('admin_password_field'),
                        controller: passwordCtrl,
                        obscureText: true,
                        decoration: InputDecoration(
                          hintText: 'كلمة مرور الآدمن',
                          prefixIcon: const Icon(Icons.lock_outline, size: 18),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        '2. اكتب عبارة "تصفير البيانات" للتأكيد:',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('purge_confirm_phrase_field'),
                        controller: phraseCtrl,
                        decoration: InputDecoration(
                          hintText: 'تصفير البيانات',
                          prefixIcon: const Icon(Icons.edit_note_rounded, size: 18),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                      if (localError != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          localError!,
                          style: const TextStyle(color: AppColors.error, fontSize: 12.5, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _isProcessing ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('إلغاء'),
                ),
                ElevatedButton.icon(
                  key: const Key('confirm_purge_button'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.error,
                    foregroundColor: Colors.white,
                  ),
                  icon: _isProcessing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.delete_sweep_rounded, size: 18),
                  label: Text(_isProcessing ? 'جاري التصفير...' : 'تأكيد التصفير والبدء'),
                  onPressed: !canSubmit
                      ? null
                      : () async {
                          setDialogState(() {
                            _isProcessing = true;
                            localError = null;
                          });

                          try {
                            final resetService = getIt<DatabaseResetService>();
                            final isPasswordValid = await resetService.verifyAdminPassword(passwordCtrl.text);
                            if (!isPasswordValid) {
                              setDialogState(() {
                                _isProcessing = false;
                                localError = 'عفواً، كلمة مرور حساب الآدمن غير صحيحة.';
                              });
                              return;
                            }

                            final result = isFullReset
                                ? await resetService.fullFactoryReset(
                                    userId: widget.userId,
                                  )
                                : await resetService.purgeTestData(
                                    userId: widget.userId,
                                    resetStock: _resetStock,
                                  );

                            if (ctx.mounted) {
                              Navigator.of(ctx).pop();
                            }

                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  backgroundColor: Colors.green.shade800,
                                  content: Text(
                                    '${result.message}\nتم حفظ النسخة الاحتياطية في: ${result.backupFilePath}',
                                  ),
                                  duration: const Duration(seconds: 3),
                                ),
                              );
                              context.read<SettingsCubit>().start();
                            }
                            await DatabaseResetService.restartAppAfterReset();
                          } catch (e) {
                            setDialogState(() {
                              _isProcessing = false;
                              localError = 'حدث خطأ أثناء التصفير: $e';
                            });
                          }
                        },
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.3), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: AppColors.error.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.error.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.warning_amber_rounded, color: AppColors.error, size: 22),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'منطقة العمليات المتقدمة للآدمن (تهيئة النظام وتصفير البيانات)',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'مخصصة لتهيئة النظام للافتتاح الحقيقي وتصفير فواتير المبيعات وحركات الخزينة التجريبية.',
                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF0FDF4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFBBF7D0)),
            ),
            child: const Row(
              children: [
                Icon(Icons.shield_outlined, color: Colors.green, size: 18),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'أمان وقائي إجباري: يقوم النظام تلقائياً بإنشاء نسخة احتياطية كاملة قبل التصفير لحماية بياناتك.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF166534), fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Material(
            color: Colors.transparent,
            child: CheckboxListTile(
              key: const Key('reset_stock_checkbox'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text(
                'تصفير كميات المخزون في جميع الأصناف إلى (0) لبدء جرد فعلي جديد',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'عند عدم التحديد، تبقى كميات المخزون للأصناف كما هي ويتم فقط تصفير فواتير المبيعات وحركات الخزينة.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
              ),
              value: _resetStock,
              activeColor: AppColors.error,
              onChanged: (val) => setState(() => _resetStock = val ?? false),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              ElevatedButton.icon(
                key: const Key('purge_test_data_button'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => _openPurgeConfirmation(context),
                icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                label: const Text(
                  'تصفير العمليات والبيانات التجريبية',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('full_factory_reset_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF991B1B),
                  side: const BorderSide(color: AppColors.error, width: 1.5),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => _openPurgeConfirmation(context, isFullReset: true),
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: const Text(
                  'ضبط المصنع الشامل (مسح كل البيانات)',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LicenseActivationCard extends StatefulWidget {
  const _LicenseActivationCard();

  @override
  State<_LicenseActivationCard> createState() => _LicenseActivationCardState();
}

class _LicenseActivationCardState extends State<_LicenseActivationCard> {
  final _keyController = TextEditingController();
  StreamSubscription<LicenseInfo>? _subscription;
  LicenseInfo? _licenseInfo;
  bool _isLoading = true;
  bool _isActivating = false;

  @override
  void initState() {
    super.initState();
    _loadStatus();
    if (getIt.isRegistered<LicenseActivationService>()) {
      _subscription = getIt<LicenseActivationService>().onStatusChanged.listen((info) {
        if (mounted) {
          setState(() => _licenseInfo = info);
        }
      });
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      if (getIt.isRegistered<LicenseActivationService>()) {
        final info = await getIt<LicenseActivationService>().checkLicenseStatus();
        if (mounted) {
          setState(() {
            _licenseInfo = info;
            _isLoading = false;
          });
        }
      } else {
        if (mounted) setState(() => _isLoading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _activateKey() async {
    final key = _keyController.text.trim();
    if (key.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('يرجى إدخال كود التفعيل أولاً.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _isActivating = true);
    try {
      final updated = await getIt<LicenseActivationService>().activateLicense(key);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('تم تفعيل النظام بنجاح: ${updated.statusMessage}'),
            backgroundColor: Colors.green.shade800,
          ),
        );
        _keyController.clear();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isActivating = false);
    }
  }

  void _copyMachineId() {
    final mid = _licenseInfo?.machineId ?? '';
    if (mid.isNotEmpty) {
      Clipboard.setData(ClipboardData(text: mid));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('تم نسخ معرّف الجهاز إلى الحافظة بنجاح.'),
          backgroundColor: AppColors.primary,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _requestActivationViaWhatsApp() async {
    final mid = _licenseInfo?.machineId.trim() ?? '';
    if (mid.isEmpty) return;

    await Clipboard.setData(ClipboardData(text: mid));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'تم نسخ معرّف الجهاز إلى الحافظة، جاري فتح واتساب لطلب كود التفعيل...',
          ),
          backgroundColor: const Color(0xFF15803D),
          duration: const Duration(seconds: 3),
        ),
      );
    }

    final message =
        'السلام عليكم، أرغب في الحصول على كود تفعيل برنامج بيعة ERP (Bay3ah ERP).\n'
        'معرّف الجهاز (Machine ID): $mid';
    final encoded = Uri.encodeComponent(message);
    final phone = AppStrings.supportWhatsAppNumber.replaceAll(RegExp(r'[^0-9]'), '');
    final uri = phone.isNotEmpty
        ? Uri.parse('https://wa.me/$phone?text=$encoded')
        : Uri.parse('https://wa.me/?text=$encoded');

    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final info = _licenseInfo;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x08000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.verified_user_rounded, color: AppColors.primary, size: 22),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'حالة ترخيص وتفعيل النظام (License Status)',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'الترخيص المشفر أوفلاين لحماية النظام والبيانات دون الحاجة للاتصال بالإنترنت.',
                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_isLoading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (info != null)
            _buildStatusBadge(info),
          const SizedBox(height: 16),
          // Machine ID Box
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.computer_rounded, size: 16, color: Color(0xFF64748B)),
                    SizedBox(width: 6),
                    Text(
                      'معرّف الجهاز المعتمد (Machine ID):',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Color(0xFF334155)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        info?.machineId ?? 'جاري جلب المعرّف...',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                          letterSpacing: 1.2,
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const Key('copy_machine_id_button'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: _copyMachineId,
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('نسخ المعرّف', style: TextStyle(fontSize: 12)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      key: const Key('whatsapp_activation_button'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: _requestActivationViaWhatsApp,
                      icon: const Icon(Icons.chat_rounded, size: 16),
                      label: const Text(
                        'طلب كود التفعيل عبر واتساب',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'أرسل معرّف الجهاز هذا للمطور لإصدار كود التفعيل المرخص والخاص بجهازك.',
                  style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // Activation Input Row
          const Text(
            'تفعيل كود الترخيص (License Activation):',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF334155)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('license_key_field'),
                  controller: _keyController,
                  decoration: InputDecoration(
                    hintText: 'أدخل كود التفعيل المعتمد (مثال: B3H-...)',
                    prefixIcon: const Icon(Icons.vpn_key_rounded, size: 18),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton.icon(
                key: const Key('activate_license_button'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: _isActivating ? null : _activateKey,
                icon: _isActivating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.check_circle_outline_rounded, size: 18),
                label: Text(
                  _isActivating ? 'جاري التفعيل...' : 'تفعيل كود الترخيص',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(LicenseInfo info) {
    Color bg;
    Color border;
    Color fg;
    IconData icon;

    switch (info.state) {
      case LicenseState.licensedLifetime:
        bg = const Color(0xFFF0FDF4);
        border = const Color(0xFFBBF7D0);
        fg = const Color(0xFF166534);
        icon = Icons.verified_rounded;
        break;
      case LicenseState.licensedExpiring:
        bg = const Color(0xFFEFF6FF);
        border = const Color(0xFFBFDBFE);
        fg = const Color(0xFF1E40AF);
        icon = Icons.timer_outlined;
        break;
      case LicenseState.trialActive:
        bg = const Color(0xFFFFFBEB);
        border = const Color(0xFFFDE68A);
        fg = const Color(0xFF92400E);
        icon = Icons.access_time_rounded;
        break;
      case LicenseState.trialExpired:
      case LicenseState.clockTampered:
        bg = const Color(0xFFFEF2F2);
        border = const Color(0xFFFECACA);
        fg = const Color(0xFF991B1B);
        icon = Icons.lock_clock_rounded;
        break;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Icon(icon, color: fg, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              info.statusMessage,
              style: TextStyle(color: fg, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _SuperAdminLockCard extends StatefulWidget {
  final String userId;

  const _SuperAdminLockCard({required this.userId});

  @override
  State<_SuperAdminLockCard> createState() => _SuperAdminLockCardState();
}

class _SuperAdminLockCardState extends State<_SuperAdminLockCard> {
  bool _isLocked = false;

  @override
  void initState() {
    super.initState();
    _loadLockState();
  }

  Future<void> _loadLockState() async {
    if (!getIt.isRegistered<FeatureGate>()) return;
    final configured = await ManagerAuthHelper.isSuperAdminPinConfigured(
      getIt<FeatureGate>(),
    );
    if (mounted) {
      setState(() => _isLocked = configured);
    }
  }

  Future<void> _configureOrClearPin() async {
    if (!getIt.isRegistered<FeatureGate>()) return;
    final gate = getIt<FeatureGate>();

    if (_isLocked) {
      final unlocked = await ManagerAuthHelper.ensureSuperAdminUnlocked(
        context,
        gate: gate,
        actionLabel: 'إلغاء قفل الدعم الفني',
      );
      if (!unlocked || !mounted) return;
      await gate.setMeta(
        ManagerAuthHelper.superAdminPinMetaKey,
        '',
        userId: widget.userId,
      );
      if (mounted) {
        setState(() => _isLocked = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم إلغاء قفل المزود / الدعم الفني'),
          ),
        );
      }
      return;
    }

    final pinCtrl = TextEditingController();
    String? errorText;
    final newPin = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Row(
            children: [
              Icon(Icons.admin_panel_settings_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'تعيين رمز المزود / الدعم الفني (Super Admin PIN)',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: TextField(
            key: const Key('setup_super_admin_pin_field'),
            controller: pinCtrl,
            obscureText: true,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'رمز PIN الجديد (4 أرقام على الأقل) *',
              errorText: errorText,
              border: const OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              key: const Key('setup_super_admin_pin_save_btn'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final val = pinCtrl.text.trim();
                if (val.length < 4) {
                  setDlgState(() => errorText = 'يجب أن لا يقل الرمز عن 4 أحرف/أرقام');
                  return;
                }
                Navigator.pop(ctx, val);
              },
              child: const Text('تفعيل القفل'),
            ),
          ],
        ),
      ),
    );

    if (newPin != null && newPin.isNotEmpty && mounted) {
      await gate.setMeta(
        ManagerAuthHelper.superAdminPinMetaKey,
        newPin,
        userId: widget.userId,
      );
      if (mounted) {
        setState(() => _isLocked = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.primary,
            content: const Text('تم تفعيل قفل المزود / الدعم الفني بنجاح'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('super_admin_lock_card'),
      elevation: 0,
      margin: EdgeInsets.zero,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.outlineVariant),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: (_isLocked ? AppColors.primary : AppColors.secondary)
                .withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            _isLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
            color: _isLocked ? AppColors.primary : AppColors.secondary,
          ),
        ),
        title: const Text(
          'حماية إعدادات الباقة وقطاع النشاط (Super Admin PIN)',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
        ),
        subtitle: Text(
          _isLocked
              ? 'مفعّل: يتطلب رمز الدعم الفني لتبديل قطاع النشاط أو موديولات الباقة'
              : 'غير مفعّل: يمكن تفعيله لمنع العبث العرضي في موديولات الباقة',
          style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceVariant),
        ),
        trailing: ElevatedButton(
          key: const Key('super_admin_pin_toggle_btn'),
          style: ElevatedButton.styleFrom(
            backgroundColor: _isLocked ? AppColors.error : AppColors.primary,
            foregroundColor: Colors.white,
          ),
          onPressed: _configureOrClearPin,
          child: Text(_isLocked ? 'إلغاء القفل' : 'تفعيل القفل'),
        ),
      ),
    );
  }
}

class _QuickSetupWizardDialog extends StatefulWidget {
  final StorePreset initialPreset;
  final Map<String, bool> initialFeatures;
  final Future<void> Function(
    StorePreset preset,
    bool applyPresetActivities,
    Map<String, bool> features,
  ) onSave;

  const _QuickSetupWizardDialog({
    required this.initialPreset,
    required this.initialFeatures,
    required this.onSave,
  });

  @override
  State<_QuickSetupWizardDialog> createState() =>
      _QuickSetupWizardDialogState();
}

class _QuickSetupWizardDialogState extends State<_QuickSetupWizardDialog> {
  static const List<String> _commercialKeys = [
    FeatureKeys.installments,
    FeatureKeys.partners,
    FeatureKeys.purchases,
    FeatureKeys.suppliers,
    FeatureKeys.shifts,
    FeatureKeys.expenses,
    FeatureKeys.creditSales,
    FeatureKeys.wholesalePricing,
    FeatureKeys.loyalty,
    FeatureKeys.promotions,
    FeatureKeys.preOrders,
    FeatureKeys.delivery,
  ];

  static const List<String> _internalKeys = [
    FeatureKeys.blindShiftClosing,
    FeatureKeys.splitPayment,
    FeatureKeys.holdBills,
    FeatureKeys.lowStockAlerts,
    FeatureKeys.whatsappDirect,
    FeatureKeys.consolidatedBatches,
    FeatureKeys.productTimestamps,
    FeatureKeys.telegramBot,
  ];

  late StorePreset _selectedPreset = widget.initialPreset;
  late final Map<String, bool> _features = {
    for (final def in FeatureKeys.definitions)
      if (!def.coreAlwaysEnabled)
        def.key: widget.initialFeatures[def.key] ?? def.defaultEnabled,
  };
  bool _applyPresetActivities = false;
  bool _isSaving = false;

  void _selectPreset(StorePreset preset) {
    setState(() {
      _selectedPreset = preset;
      _applyPresetActivities = true;
      for (final def in FeatureKeys.definitions) {
        if (!def.coreAlwaysEnabled) {
          _features[def.key] = def.defaultEnabled;
        }
      }
      _features[FeatureKeys.delivery] =
          (preset == StorePreset.hospitality || preset == StorePreset.fashion);
      _features[FeatureKeys.installments] = preset.enableInstallments;
      _features[FeatureKeys.preOrders] = false;
      _features[FeatureKeys.mobileImeiUsed] =
          (preset == StorePreset.electronics);
    });
  }

  void _toggleFeature(String key, bool val) {
    setState(() {
      _features[key] = val;
      if (val) {
        final def = FeatureKeys.byKey[key];
        if (def != null) {
          for (final dep in def.dependencies) {
            if (_features.containsKey(dep)) {
              _features[dep] = true;
            }
          }
        }
      } else {
        for (final other in FeatureKeys.definitions) {
          if (!other.coreAlwaysEnabled && other.dependencies.contains(key)) {
            _features[other.key] = false;
          }
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.outlineVariant),
                    ),
                    child: Icon(
                      Icons.auto_fix_high_rounded,
                      color: AppColors.primary,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'معالج تهيئة المتجر السريع',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'إعادة ضبط القالب والمزايا التجارية والداخلية دون المساس ببيانات العملاء أو الفواتير أو الحسابات.',
                          style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Divider(height: 1, color: AppColors.outlineVariant),
              const SizedBox(height: 12),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '1) قالب النشاط التجاري:',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in StorePreset.onboardingPresets)
                            ChoiceChip(
                              key: Key('wizard_preset_${preset.code}'),
                              avatar: Icon(preset.icon, size: 16),
                              label: Text(preset.title),
                              selected: _selectedPreset == preset,
                              onSelected: (_) => _selectPreset(preset),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      _buildWizardGroup(
                        title: 'أ) المزايا التجارية والأقسام',
                        keys: _commercialKeys,
                      ),
                      const SizedBox(height: 16),
                      _buildWizardGroup(
                        title: 'ب) المزايا الداخلية والرقابية',
                        keys: _internalKeys,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Divider(height: 1, color: AppColors.outlineVariant),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'تبقى كافة الفواتير والعملاء والحسابات كما هي دون أي تغيير.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
                    child: const Text('إلغاء'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    key: const Key('quick_setup_wizard_save_btn'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                    ),
                    onPressed: _isSaving
                        ? null
                        : () async {
                            setState(() => _isSaving = true);
                            final messenger = ScaffoldMessenger.of(context);
                            final navigator = Navigator.of(context);
                            await widget.onSave(
                              _selectedPreset,
                              _applyPresetActivities,
                              _features,
                            );
                            if (mounted) {
                              navigator.pop();
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'تم حفظ إعدادات معالج المتجر السريع بنجاح',
                                  ),
                                ),
                              );
                            }
                          },
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      _isSaving ? 'جاري الحفظ...' : 'حفظ وتطبيق',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWizardGroup({
    required String title,
    required List<String> keys,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 8),
          for (int i = 0; i < keys.length; i++) ...[
            if (FeatureKeys.byKey[keys[i]] != null) ...[
              _buildWizardFeatureRow(FeatureKeys.byKey[keys[i]]!),
              if (i < keys.length - 1)
                Divider(height: 12, color: AppColors.outlineVariant),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildWizardFeatureRow(FeatureDefinition def) {
    final enabled = _features[def.key] ?? def.defaultEnabled;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                def.label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              if (def.description.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  def.description,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Switch(
          key: Key('wizard_feature_${def.key}'),
          value: enabled,
          onChanged: (v) => _toggleFeature(def.key, v),
          activeThumbColor: AppColors.primary,
        ),
      ],
    );
  }
}
