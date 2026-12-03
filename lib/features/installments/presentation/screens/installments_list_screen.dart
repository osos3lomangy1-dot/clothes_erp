import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/custom_date_range_dialog.dart';
import '../../../../core/widgets/keyboard_list_navigator.dart';
import '../../../customers/domain/repositories/customer_repository.dart';
import '../../../invoices/data/services/receipt_settings_service.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../../reports/presentation/widgets/installments_report_section.dart';
import '../../domain/entities/customer_installments_summary.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/installment_calculator.dart';
import '../../domain/services/installment_whatsapp_helper.dart';
import '../../data/services/manager_pin_service.dart';
import '../cubits/installments_list_cubit.dart';
import 'installment_detail_screen.dart';
import 'installment_plans_screen.dart';
import '../widgets/promissory_note_delivery_dialog.dart';

class InstallmentsListScreen extends StatelessWidget {
  final String? initialFilter;
  final bool initialOverdueOnly;

  const InstallmentsListScreen({
    super.key,
    this.initialFilter,
    this.initialOverdueOnly = false,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveFilter = initialOverdueOnly ? 'overdue' : initialFilter;
    return BlocProvider(
      create: (context) {
        final cubit = getIt<InstallmentsListCubit>();
        if (effectiveFilter != null && effectiveFilter.isNotEmpty) {
          cubit.setFilter(effectiveFilter);
        }
        return cubit;
      },
      child: const _InstallmentsListView(),
    );
  }
}

class _InstallmentsListView extends StatefulWidget {
  const _InstallmentsListView();

  @override
  State<_InstallmentsListView> createState() => _InstallmentsListViewState();
}

class _InstallmentsListViewState extends State<_InstallmentsListView> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String? _selectedContractId;
  bool _showPlans = false;

  @override
  void initState() {
    super.initState();
    _guardFeature();
  }

  Future<void> _guardFeature() async {
    final enabled =
        await getIt<FeatureGate>().isEnabled(FeatureKeys.installments);
    if (!enabled && mounted) {
      if (Navigator.canPop(context)) {
        Navigator.of(context).pop();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ميزة التقسيط غير مفعلة')),
      );
    }
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<InstallmentsListCubit>();

    if (_selectedContractId != null) {
      return InstallmentDetailScreen(
        contractId: _selectedContractId!,
        onBack: () {
          setState(() => _selectedContractId = null);
          cubit.loadGrouped();
        },
      );
    }
    if (_showPlans) {
      return InstallmentPlansScreen(
        onBack: () => setState(() => _showPlans = false),
      );
    }

    return KeyboardListNavigator(
      searchFocusNode: _searchFocusNode,
      onEscape: () {
        if (_searchController.text.isNotEmpty) {
          _searchController.clear();
          cubit.setSearchQuery('');
          setState(() {});
        }
        FocusManager.instance.primaryFocus?.unfocus();
      },
      child: DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: AppColors.surface,
        appBar: AppBar(
          backgroundColor: Colors.white,
          elevation: 0,
          leading: Navigator.canPop(context)
              ? IconButton(
                  icon: const Icon(Icons.arrow_back_rounded,
                      color: AppColors.onSurface),
                  tooltip: 'رجوع',
                  onPressed: () => Navigator.of(context).maybePop(),
                )
              : null,
          title: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'إدارة عقود التقسيط',
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                    color: AppColors.onSurface),
              ),
              Text(
                'متابعة الأقساط، الدفعات، والتحصيل',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: Icon(Icons.list_alt_rounded, color: AppColors.primary),
              tooltip: 'خطط التقسيط',
              onPressed: () => setState(() => _showPlans = true),
            ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded, color: AppColors.onSurface),
              tooltip: 'تحديث',
              onPressed: () => cubit.loadGrouped(),
            ),
          ],
          bottom: TabBar(
            labelColor: AppColors.primary,
            unselectedLabelColor: Colors.grey.shade600,
            indicatorColor: AppColors.primary,
            indicatorWeight: 2.5,
            tabs: const [
              Tab(
                icon: Icon(Icons.receipt_long_rounded, size: 18),
                text: 'عقود التقسيط',
              ),
              Tab(
                icon: Icon(Icons.analytics_outlined, size: 18),
                text: 'إحصائيات والتحصيل',
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            Column(
        children: [
          // Header: Search & Filter chips
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              children: [
                TextField(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onChanged: cubit.setSearchQuery,
                  decoration: InputDecoration(
                    hintText: 'ابحث باسم العميل أو رقم العقد...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _searchController.clear();
                              cubit.setSearchQuery('');
                              setState(() {});
                            },
                          )
                        : null,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: Colors.black12),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                  ),
                ),
                const SizedBox(height: 12),
                BlocBuilder<InstallmentsListCubit, InstallmentsListState>(
                  builder: (context, state) {
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _filterChip(context,
                              label: 'الكل',
                              value: 'all',
                              selected: state.filter == 'all'),
                          const SizedBox(width: 8),
                          _filterChip(context,
                              label: 'نشط',
                              value: 'active',
                              selected: state.filter == 'active'),
                          const SizedBox(width: 8),
                          _filterChip(context,
                              label: 'متأخر',
                              value: 'overdue',
                              selected: state.filter == 'overdue'),
                          const SizedBox(width: 8),
                          _filterChip(context,
                              label: 'إجراء قانوني',
                              value: 'legal_case',
                              selected: state.filter == 'legal_case'),
                          const SizedBox(width: 8),
                          _filterChip(context,
                              label: 'مكتمل',
                              value: 'completed',
                              selected: state.filter == 'completed'),
                          const SizedBox(width: 8),
                          _filterChip(context,
                              label: 'ملغي',
                              value: 'cancelled',
                              selected: state.filter == 'cancelled'),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                BlocBuilder<InstallmentsListCubit, InstallmentsListState>(
                  builder: (context, state) {
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          Icon(Icons.date_range_rounded, size: 16, color: AppColors.primary),
                          const SizedBox(width: 8),
                          _dateFilterChip(context,
                              label: 'كل المواعيد',
                              value: 'all_dates',
                              selected: state.dateFilter == 'all_dates'),
                          const SizedBox(width: 6),
                          _dateFilterChip(context,
                              label: 'مستحق اليوم',
                              value: 'today',
                              selected: state.dateFilter == 'today'),
                          const SizedBox(width: 6),
                          _dateFilterChip(context,
                              label: 'مستحق هذا الأسبوع',
                              value: 'this_week',
                              selected: state.dateFilter == 'this_week'),
                          const SizedBox(width: 6),
                          _dateFilterChip(context,
                              label: 'مستحق هذا الشهر',
                              value: 'this_month',
                              selected: state.dateFilter == 'this_month'),
                          const SizedBox(width: 6),
                          _dateFilterChip(context,
                              label: state.dateFilter == 'custom' &&
                                      state.customFromDate != null &&
                                      state.customToDate != null
                                  ? 'من ${state.customFromDate!.day}/${state.customFromDate!.month} إلى ${state.customToDate!.day}/${state.customToDate!.month}'
                                  : 'فترة مخصصة',
                              value: 'custom',
                              selected: state.dateFilter == 'custom',
                              onCustomTap: () async {
                                final now = DateTime.now();
                                final range = await showCustomDateRangeDialog(
                                  context: context,
                                  firstDate: DateTime(now.year - 2),
                                  lastDate: DateTime(now.year + 5),
                                  initialDateRange: state.customFromDate != null && state.customToDate != null
                                      ? DateTimeRange(start: state.customFromDate!, end: state.customToDate!)
                                      : DateTimeRange(start: now, end: now.add(const Duration(days: 7))),
                                );
                                  if (range != null && context.mounted) {
                                    context.read<InstallmentsListCubit>().setDateFilter(
                                      'custom',
                                      customFrom: range.start,
                                      customTo: range.end,
                                    );
                                  }
                                }),
                          const SizedBox(width: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.outlineVariant),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.sort_rounded, size: 16, color: AppColors.primary),
                                const SizedBox(width: 6),
                                const Text(
                                  'ترتيب حسب:',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(width: 6),
                                DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    key: const Key('installments_sort_dropdown'),
                                    value: state.sortBy,
                                    isDense: true,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primary,
                                    ),
                                    items: const [
                                      DropdownMenuItem(value: 'default', child: Text('الافتراضي')),
                                      DropdownMenuItem(value: 'most_overdue', child: Text('الأكثر تأخيراً')),
                                      DropdownMenuItem(value: 'soonest_due', child: Text('الأقرب استحقاقاً')),
                                      DropdownMenuItem(value: 'highest_remaining', child: Text('الأعلى متبقياً')),
                                    ],
                                    onChanged: (val) {
                                      if (val != null) {
                                        context.read<InstallmentsListCubit>().setSortBy(val);
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 1, color: Colors.black12),

          // Grouped Customers List
          Expanded(
            child: BlocBuilder<InstallmentsListCubit, InstallmentsListState>(
              builder: (context, state) {
                if (state.status == InstallmentsListStatus.loading) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (state.status == InstallmentsListStatus.error) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              color: Colors.red, size: 48),
                          const SizedBox(height: 12),
                          Text(
                            'خطأ: ${state.errorMessage ?? "حدث خطأ أثناء تحميل العقود"}',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () => cubit.loadGrouped(),
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('إعادة المحاولة'),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                if (state.groupedByCustomer.isEmpty) {
                  final isFiltered =
                      state.searchQuery.isNotEmpty || state.filter != 'all';
                  return AppEmptyState(
                    icon: Icons.assignment_outlined,
                    title: isFiltered
                        ? 'لا توجد عقود مطابقة للبحث'
                        : 'لا توجد عقود تقسيط مسجلة حتى الآن',
                    subtitle: isFiltered
                        ? 'جرّب تغيير الفلتر أو مسح نص البحث لعرض العقود.'
                        : 'عند إتمام عملية بيع بالتقسيط من الكاشير، ستظهر عقود العملاء هنا تلقائياً.',
                    actionLabel: isFiltered ? 'إعادة تعيين الفلاتر' : null,
                    onAction: isFiltered
                        ? () {
                            _searchController.clear();
                            cubit.setSearchQuery('');
                            cubit.setFilter('all');
                            setState(() {});
                          }
                        : null,
                  );
                }

                return Column(
                  children: [
                    if (state.metaWarning != null)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: Colors.amber.shade800,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                state.metaWarning!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.amber.shade900,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: state.groupedByCustomer.length,
                        separatorBuilder: (context, index) =>
                            const SizedBox(height: 12),
                        itemBuilder: (context, index) {
                          final summary = state.groupedByCustomer[index];
                          return CustomerInstallmentsCard(
                            summary: summary,
                            onContractTap: (contract) {
                              setState(() => _selectedContractId = contract.id);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
            ListView(
              padding: const EdgeInsets.all(16),
              children: const [InstallmentsReportSection()],
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _filterChip(
    BuildContext context, {
    required String label,
    required String value,
    required bool selected,
  }) {
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) =>
          context.read<InstallmentsListCubit>().setFilter(value),
      selectedColor: AppColors.primary.withValues(alpha: 0.15),
      checkmarkColor: AppColors.primary,
      labelStyle: TextStyle(
        color: selected ? AppColors.primary : Colors.black87,
        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
      ),
    );
  }

  Widget _dateFilterChip(
    BuildContext context, {
    required String label,
    required String value,
    required bool selected,
    VoidCallback? onCustomTap,
  }) {
    return InkWell(
      onTap: () {
        if (value == 'custom' && onCustomTap != null) {
          onCustomTap();
        } else {
          context.read<InstallmentsListCubit>().setDateFilter(value);
        }
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary
              : AppColors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.outlineVariant,
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'Cairo',
            color: selected ? Colors.white : AppColors.onSurface,
            fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class CustomerInstallmentsCard extends StatefulWidget {
  final CustomerInstallmentsSummary summary;
  final void Function(CustomerInstallmentEntity contract) onContractTap;
  final VoidCallback? onPaymentSuccess;

  const CustomerInstallmentsCard({
    super.key,
    required this.summary,
    required this.onContractTap,
    this.onPaymentSuccess,
  });

  @override
  State<CustomerInstallmentsCard> createState() =>
      _CustomerInstallmentsCardState();
}

class _CustomerInstallmentsCardState extends State<CustomerInstallmentsCard> {
  bool _expanded = false;
  final TextEditingController _amountController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _handleBulkPayment(CustomerInstallmentsSummary s) async {
    final text = _amountController.text.trim();
    final amountPounds = double.tryParse(text);
    if (amountPounds == null || amountPounds <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('يرجى إدخال مبلغ سداد صحيح أكبر من صفر'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final amountPiasters = (amountPounds * 100).round();
    if (amountPiasters > s.totalRemainingPiasters) {
      final totalPounds = (s.totalRemainingPiasters / 100).toStringAsFixed(2);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'المبلغ المدخل ($amountPounds ج.م) أكبر من إجمالي مديونية العميل ($totalPounds ج.م)',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    // Check manager PIN requirement
    final pinService = getIt<ManagerPinService>();
    final isPinReq = await pinService.isPinRequired();
    String pin = '';

    if (!mounted) return;

    if (isPinReq) {
      final inputPin = await showDialog<String>(
        context: context,
        builder: (ctx) => _BulkPaymentPinDialog(
          customerName: s.customerName,
          amountPounds: amountPounds,
          totalRemainingPounds: s.totalRemainingPiasters / 100,
        ),
      );
      if (inputPin == null || inputPin.isEmpty) return;
      pin = inputPin;
    } else {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.bolt, color: Colors.green, size: 24),
              SizedBox(width: 8),
              Text('تأكيد السداد المجمع'),
            ],
          ),
          content: Text(
            'هل أنت متأكد من تسجيل سداد بمبلغ $amountPounds ج.م للعميل "${s.customerName}" وتوزيعه آلياً على الأقساط الأقدم فالأحدث؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تأكيد السداد'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    if (!mounted) return;
    setState(() => _isSubmitting = true);

    try {
      final facade = getIt<InstallmentsFacade>();
      final result = await facade.recordBulkCustomerPayment(
        customerId: s.customerId,
        amountPiasters: amountPiasters,
        paymentMethod: 'cash',
        pin: pin,
        notes: 'سداد سريع مجمع',
      );

      if (!mounted) return;
      setState(() => _isSubmitting = false);

      result.fold(
        (failure) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(failure.message),
              backgroundColor: Colors.red,
            ),
          );
        },
        (bulkResult) async {
          _amountController.clear();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.green.shade800,
              content: Row(
                children: [
                  const Icon(Icons.check_circle, color: Colors.white),
                  const SizedBox(width: 8),
                  Text(
                    'تم بنجاح سداد $amountPounds ج.م وتوزيعها على ${bulkResult.affectedContractsCount} عقد/عقود بنظام الأقدم فالأحدث',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          );

          // Check if any contracts for this customer are now fully completed
          final contractsRes = await facade.listContracts(customerId: s.customerId);
          final contracts = contractsRes.getOrElse(() => []);
          for (final contract in contracts) {
            if (contract.remainingPiasters <= 0 &&
                !contract.promissoryNoteDelivered &&
                contract.hasPromissoryNote) {
              if (!mounted) break;
              final result = await showPromissoryNoteDeliveryDialog(
                context,
                customerName: s.customerName,
                contractNumber: contract.id.substring(0, 8).toUpperCase(),
              );
              if (result != null && mounted) {
                await facade.markPromissoryNoteDelivered(
                  contractId: contract.id,
                  delivered: result != PromissoryNoteDeliveryResult.inSafe,
                  deliveredAt: result == PromissoryNoteDeliveryResult.delivered
                      ? DateTime.now()
                      : null,
                  hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
                );
              }
            }
          }

          if (widget.onPaymentSuccess != null) {
            widget.onPaymentSuccess!();
          } else {
            try {
              if (mounted) {
                context.read<InstallmentsListCubit>().loadGrouped();
              }
            } catch (_) {}
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('حدث خطأ: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Widget _buildQuickPaymentField(
      BuildContext context, CustomerInstallmentsSummary s,
      {required bool isFullWidth}) {
    if (s.totalRemainingPiasters <= 0) return const SizedBox.shrink();

    final content = Container(
      height: 40,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Center(
              child: TextField(
                controller: _amountController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: AppColors.onSurface,
                ),
                decoration: InputDecoration(
                  hintText: 'مبلغ السداد',
                  hintStyle:
                      TextStyle(fontSize: 12, color: Colors.grey.shade500),
                  suffixText: 'ج.م',
                  suffixStyle: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey.shade600,
                  ),
                  filled: false,
                  isCollapsed: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                onSubmitted: (_) => _handleBulkPayment(s),
              ),
            ),
          ),
          Material(
            color: Colors.green.shade700,
            child: InkWell(
              onTap: _isSubmitting ? null : () => _handleBulkPayment(s),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.payments_rounded,
                                size: 16, color: Colors.white),
                            SizedBox(width: 5),
                            Text(
                              'سداد سريع',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    if (isFullWidth) {
      return content;
    } else {
      return SizedBox(
        width: 260,
        child: content,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    final now = DateTime.now();

    final hasLegalCase = s.contracts.any((c) => c.statusAt(now) == 'legal_case');
    final hasOverdue = s.contracts.any((c) => c.statusAt(now) == 'overdue');
    final hasActive = s.contracts.any((c) => c.statusAt(now) == 'active');
    final allCompleted =
        s.contracts.every((c) => c.statusAt(now) == 'completed');
    final overallStatus = hasLegalCase
        ? 'legal_case'
        : hasOverdue
            ? 'overdue'
            : hasActive
                ? 'active'
                : allCompleted
                    ? 'completed'
                    : s.contracts.isNotEmpty
                        ? s.contracts.first.statusAt(now)
                        : 'active';

    final statusBadge = _getStatusBadge(overallStatus);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 650;

        return Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Colors.black12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                title: isCompact
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  s.customerName,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold, fontSize: 16),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: statusBadge.backgroundColor,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  statusBadge.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: statusBadge.color,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (s.totalRemainingPiasters > 0) ...[
                            const SizedBox(height: 8),
                            _buildQuickPaymentField(context, s,
                                isFullWidth: true),
                          ],
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              s.customerName,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 16),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (s.totalRemainingPiasters > 0) ...[
                            _buildQuickPaymentField(context, s,
                                isFullWidth: false),
                            const SizedBox(width: 8),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: statusBadge.backgroundColor,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              statusBadge.label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: statusBadge.color,
                              ),
                            ),
                          ),
                        ],
                      ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Builder(
                    builder: (context) {
                      var nextDueMap = const <String, ContractNextDueInfo>{};
                      try {
                        nextDueMap = context
                            .watch<InstallmentsListCubit>()
                            .state
                            .nextDueByContractId;
                      } catch (_) {}
                      DateTime? dueFor(CustomerInstallmentEntity c) =>
                          nextDueMap[c.id]?.dueDate ?? c.nextDueDate;
                      final activeContractsWithDue = s.contracts
                          .where(
                            (c) =>
                                c.remainingPiasters > 0 &&
                                c.status != 'completed' &&
                                c.status != 'cancelled' &&
                                dueFor(c) != null,
                          )
                          .toList()
                        ..sort((a, b) => dueFor(a)!.compareTo(dueFor(b)!));
                      final earliestContract = activeContractsWithDue.isNotEmpty
                          ? activeContractsWithDue.first
                          : null;
                      final earliestDue =
                          earliestContract != null ? dueFor(earliestContract) : null;
                      String? dueLabel;
                      IconData dueIcon = Icons.event_rounded;
                      if (earliestContract != null && earliestDue != null) {
                        final today = DateTime(now.year, now.month, now.day);
                        final dueOnly = DateTime(
                          earliestDue.year,
                          earliestDue.month,
                          earliestDue.day,
                        );
                        final diffDays = today.difference(dueOnly).inDays;
                        final dueStr =
                            '${earliestDue.year}/${earliestDue.month.toString().padLeft(2, '0')}/${earliestDue.day.toString().padLeft(2, '0')}';
                        final mappedAmount =
                            nextDueMap[earliestContract.id]?.remainingPiasters;
                        final nextAmount = mappedAmount ??
                            (earliestContract.monthlyAmountPiasters > 0 &&
                                    earliestContract.monthlyAmountPiasters <
                                        earliestContract.remainingPiasters
                                ? earliestContract.monthlyAmountPiasters
                                : earliestContract.remainingPiasters);
                        if (diffDays > 0) {
                          dueLabel = 'متأخر منذ $diffDays يوم ($dueStr)';
                          dueIcon = Icons.warning_amber_rounded;
                        } else if (diffDays == 0) {
                          dueLabel = 'مستحق اليوم (${Money(nextAmount).toDisplay()} ج.م)';
                          dueIcon = Icons.today_rounded;
                        } else {
                          dueLabel =
                              'القسط القادم: ${Money(nextAmount).toDisplay()} ج.م يوم $dueStr';
                        }
                      }

                      return Wrap(
                        spacing: 12,
                        runSpacing: 6,
                        children: [
                          _metricChip(
                            Icons.description_rounded,
                            s.contractsCount == 1
                                ? 'الأقساط: ${s.contracts.first.durationMonths} (${InstallmentCalculator.formatIntervalLabel(s.contracts.first.intervalDays)})'
                                : '${s.contractsCount} عقود',
                          ),
                          _metricChip(
                            Icons.money_off_rounded,
                            'متبقي: ${Money(s.totalRemainingPiasters).toDisplay()} ج.م',
                          ),
                          _metricChip(
                            Icons.calendar_month_rounded,
                            'قيمة القسط: ${Money(s.totalMonthlyAmountPiasters).toDisplay()} ج.م',
                          ),
                          if (dueLabel != null)
                            _metricChip(
                              dueIcon,
                              dueLabel,
                            ),
                        ],
                      );
                    },
                  ),
                ),
                trailing: IconButton(
                  icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                  tooltip: _expanded ? 'إخفاء العقود' : 'عرض العقود',
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
                onTap: () => setState(() => _expanded = !_expanded),
              ),
              if (_expanded) ...[
                const Divider(height: 1),
                ...s.contracts.map((contract) {
                  final cStatus = contract.statusAt(now);
                  final badge = _getStatusBadge(cStatus);
                  final shortId = contract.id.length > 8
                      ? contract.id.substring(0, 8)
                      : contract.id;
                  var nextDue = contract.nextDueDate;
                  try {
                    nextDue = context
                            .read<InstallmentsListCubit>()
                            .state
                            .nextDueByContractId[contract.id]
                            ?.dueDate ??
                        contract.nextDueDate;
                  } catch (_) {}
                  final nextDueStr = nextDue != null
                      ? ' | استحقاق: ${nextDue.year}/${nextDue.month.toString().padLeft(2, '0')}/${nextDue.day.toString().padLeft(2, '0')}'
                      : '';
                  return ListTile(
                    dense: true,
                    leading: Icon(Icons.receipt_long_rounded,
                        size: 20, color: AppColors.primary),
                    title: Text('عقد #$shortId',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '${contract.durationMonths} أقساط (${InstallmentCalculator.formatIntervalLabel(contract.intervalDays)}) | متبقي: ${Money(contract.remainingPiasters).toDisplay()} ج.م | قسط: ${Money(contract.monthlyAmountPiasters).toDisplay()} ج.م$nextDueStr',
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (cStatus == 'active' || cStatus == 'overdue')
                          IconButton(
                            icon: const Icon(
                              Icons.chat_rounded,
                              color: Color(0xFF16A34A),
                              size: 20,
                            ),
                            tooltip: 'تذكير واتساب',
                            onPressed: () => _sendContractWhatsAppReminder(
                              context,
                              customerId: s.customerId,
                              customerName: s.customerName,
                              contract: contract,
                              isOverdue: cStatus == 'overdue',
                            ),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: badge.backgroundColor,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badge.label,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: badge.color,
                            ),
                          ),
                        ),
                      ],
                    ),
                    onTap: () => widget.onContractTap(contract),
                  );
                }),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _sendContractWhatsAppReminder(
    BuildContext context, {
    required String customerId,
    required String customerName,
    required CustomerInstallmentEntity contract,
    required bool isOverdue,
  }) async {
    String? primaryPhone;
    if (getIt.isRegistered<CustomerRepository>()) {
      final res = await getIt<CustomerRepository>().getCustomerById(customerId);
      res.fold((_) {}, (c) => primaryPhone = c?.phone);
    }

    if (!context.mounted) return;
    final recipients = InstallmentWhatsAppHelper.collectRecipients(
      primaryPhone: primaryPhone,
      secondaryPhone: contract.secondaryPhone,
      guarantorName: contract.guarantorName,
      guarantorPhone: contract.guarantorPhone,
    );

    if (recipients.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا يوجد رقم هاتف مسجل للعميل أو الضامن'),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }

    WhatsAppRecipientOption? chosen;
    if (recipients.length == 1) {
      chosen = recipients.first;
    } else {
      chosen = await showDialog<WhatsAppRecipientOption>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text(
            'اختر مستلم تذكير الواتساب',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold, fontSize: 16),
          ),
          children: recipients
              .map(
                (r) => SimpleDialogOption(
                  onPressed: () => Navigator.of(ctx).pop(r),
                  child: Row(
                    children: [
                      Icon(
                        r.isGuarantor ? Icons.verified_user_outlined : Icons.person_outline,
                        color: const Color(0xFF16A34A),
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r.label, style: const TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold, fontSize: 13)),
                            Text(r.phone, style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
              .toList(),
        ),
      );
    }

    if (chosen == null || !context.mounted) return;

    final storeName = ReceiptSettingsService.current.storeName.trim().isNotEmpty
        ? ReceiptSettingsService.current.storeName.trim()
        : 'متجر بيعة';

    ContractNextDueInfo? nextDueInfo;
    try {
      nextDueInfo = context
          .read<InstallmentsListCubit>()
          .state
          .nextDueByContractId[contract.id];
    } catch (_) {}
    final uri = InstallmentWhatsAppHelper.buildWhatsAppUri(
      phone: chosen.phone,
      storeName: storeName,
      customerName: customerName,
      dueAmountPiasters: nextDueInfo?.remainingPiasters ??
          (contract.monthlyAmountPiasters > 0
              ? contract.monthlyAmountPiasters
              : contract.remainingPiasters),
      dueDate: nextDueInfo?.dueDate ?? contract.nextDueDate,
      isOverdue: isOverdue,
      overduePiasters: isOverdue ? contract.remainingPiasters : null,
      isGuarantor: chosen.isGuarantor,
      guarantorName: chosen.guarantorName,
    );

    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Widget _metricChip(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: AppColors.primary),
        const SizedBox(width: 4),
        Text(label,
            style: TextStyle(
                fontSize: 12,
                color: Colors.grey.shade800,
                fontWeight: FontWeight.w500)),
      ],
    );
  }

  _StatusBadge _getStatusBadge(String status) {
    switch (status) {
      case 'active':
        return _StatusBadge(
          label: 'نشط',
          color: Colors.blue.shade800,
          backgroundColor: Colors.blue.shade50,
        );
      case 'overdue':
        return _StatusBadge(
          label: 'متأخر',
          color: Colors.red.shade800,
          backgroundColor: Colors.red.shade50,
        );
      case 'legal_case':
        return _StatusBadge(
          label: 'إجراء قانوني',
          color: Colors.amber.shade900,
          backgroundColor: Colors.amber.shade50,
        );
      case 'completed':
        return _StatusBadge(
          label: 'مكتمل',
          color: AppColors.success,
          backgroundColor: const Color(0xFFECFDF5),
        );
      case 'written_off':
      case 'cancelled_bad_debt':
        return _StatusBadge(
          label: 'دين معدوم (تهرب)',
          color: AppColors.error,
          backgroundColor: const Color(0xFFFEF2F2),
        );
      case 'cancelled':
        return _StatusBadge(
          label: 'ملغي',
          color: Colors.grey.shade800,
          backgroundColor: Colors.grey.shade200,
        );
      default:
        return _StatusBadge(
          label: status,
          color: Colors.grey.shade700,
          backgroundColor: Colors.grey.shade100,
        );
    }
  }
}

class _StatusBadge {
  final String label;
  final Color color;
  final Color backgroundColor;

  _StatusBadge({
    required this.label,
    required this.color,
    required this.backgroundColor,
  });
}

class _BulkPaymentPinDialog extends StatefulWidget {
  final String customerName;
  final double amountPounds;
  final double totalRemainingPounds;

  const _BulkPaymentPinDialog({
    required this.customerName,
    required this.amountPounds,
    required this.totalRemainingPounds,
  });

  @override
  State<_BulkPaymentPinDialog> createState() => _BulkPaymentPinDialogState();
}

class _BulkPaymentPinDialogState extends State<_BulkPaymentPinDialog> {
  final _pinController = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.lock_outline_rounded, color: AppColors.primary),
          SizedBox(width: 8),
          Text('تأكيد سداد قسط بالرقم السري'),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'سيتم سداد ${widget.amountPounds} ج.م للعميل "${widget.customerName}" وتوزيعها بنظام الأقدم فالأحدث.',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pinController,
            obscureText: _obscure,
            keyboardType: TextInputType.number,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'الرقم السري للمدير',
              prefixIcon: const Icon(Icons.password_rounded),
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onSubmitted: (val) {
              if (val.trim().isNotEmpty) {
                Navigator.of(context).pop(val.trim());
              }
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إلغاء'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
          onPressed: () {
            final pin = _pinController.text.trim();
            if (pin.isNotEmpty) {
              Navigator.of(context).pop(pin);
            }
          },
          child: const Text('تأكيد السداد'),
        ),
      ],
    );
  }
}
