import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../auth/data/datasources/auth_local_data_source.dart';
import '../../../customers/domain/repositories/customer_repository.dart';
import '../../../customers/presentation/widgets/customer_profile_dialog.dart';
import '../../../invoices/data/services/receipt_settings_service.dart';
import '../../../invoices/presentation/widgets/invoice_details_dialog.dart';
import '../../data/services/installment_automation_settings_service.dart';
import '../../data/services/manager_pin_service.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/entities/installment_payment_entity.dart';
import '../../domain/entities/installment_schedule_entry.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/customer_credit_score.dart';
import '../../domain/services/installment_calculator.dart';
import '../../domain/services/installment_whatsapp_helper.dart';
import '../../../invoices/domain/entities/invoice_details_entity.dart';
import '../../../invoices/domain/entities/invoice_item_details_entity.dart';
import '../../../invoices/domain/repositories/invoices_repository.dart';
import '../../../invoices/presentation/services/receipt_pdf_service.dart';
import '../cubits/installment_detail_cubit.dart';
import '../widgets/defer_installment_dialog.dart';
import '../widgets/early_settlement_dialog.dart';
import '../widgets/promissory_note_delivery_dialog.dart';
import '../widgets/reschedule_installment_dialog.dart';
import 'record_payment_screen.dart';

class InstallmentDetailScreen extends StatelessWidget {
  final String contractId;
  final VoidCallback? onBack;

  const InstallmentDetailScreen({
    super.key,
    required this.contractId,
    this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => InstallmentDetailCubit(
        contractId: contractId,
        facade: getIt<InstallmentsFacade>(),
        customerRepo: getIt<CustomerRepository>(),
      ),
      child: _InstallmentDetailView(onBack: onBack),
    );
  }
}

class _InstallmentDetailView extends StatefulWidget {
  final VoidCallback? onBack;

  const _InstallmentDetailView({this.onBack});

  @override
  State<_InstallmentDetailView> createState() => _InstallmentDetailViewState();
}

class _InstallmentDetailViewState extends State<_InstallmentDetailView> {
  @override
  void initState() {
    super.initState();
    _guardFeature();
  }

  Future<void> _guardFeature() async {
    final enabled = await getIt<FeatureGate>().isEnabled(
      FeatureKeys.installments,
    );
    if (!enabled && mounted) {
      if (Navigator.canPop(context)) {
        Navigator.of(context).pop();
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ميزة التقسيط غير مفعلة')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<InstallmentDetailCubit>();

    final handleBack = widget.onBack ?? () => Navigator.of(context).maybePop();

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): handleBack},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xFFF8F9FC),
          appBar: AppBar(
            backgroundColor: Colors.white,
            elevation: 0,
            surfaceTintColor: Colors.transparent,
            shape: const Border(bottom: BorderSide(color: Color(0xFFE5E7EB))),
            leadingWidth: widget.onBack != null ? 132 : null,
            leading: widget.onBack != null
                ? TextButton.icon(
                    onPressed: handleBack,
                    icon: Icon(
                      Icons.arrow_forward_rounded,
                      size: 18,
                      color: AppColors.primary,
                    ),
                    label: Text(
                      'رجوع للعقود',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: AppColors.primary,
                      ),
                    ),
                  )
                : IconButton(
                    icon: const Icon(
                      Icons.arrow_forward_rounded,
                      color: AppColors.onSurface,
                    ),
                    tooltip: 'رجوع للعقود',
                    onPressed: handleBack,
                  ),
            title: Text(
              'تفاصيل عقد التقسيط',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: AppColors.onSurface,
              ),
            ),
            actions: [
              BlocBuilder<InstallmentDetailCubit, InstallmentDetailState>(
                builder: (context, state) {
                  if (state.contract == null) return const SizedBox.shrink();
                  return IconButton(
                    icon: const Icon(
                      Icons.print_outlined,
                      color: AppColors.onSurface,
                    ),
                    tooltip: 'طباعة العقد وجدول السداد',
                    onPressed: () async {
                      final contract = state.contract!;
                      final invoicesRepo = getIt<InvoicesRepository>();
                      final invRes = await invoicesRepo.getInvoiceById(
                        contract.saleId,
                      );
                      InvoiceDetailsEntity? invoice = invRes.fold(
                        (_) => null,
                        (i) => i,
                      );

                      invoice ??= InvoiceDetailsEntity(
                        id: contract.saleId,
                        shortRef: contract.saleId.length >= 8
                            ? contract.saleId.substring(0, 8).toUpperCase()
                            : contract.saleId,
                        date: contract.createdAt,
                        cashierId: contract.createdBy,
                        customerName: state.customerName,
                        subtotal: contract.totalPiasters,
                        total: contract.totalPiasters,
                        paymentMethod: 'installment',
                        items: [
                          InvoiceItemDetailsEntity(
                            id: contract.id,
                            variantId: contract.id,
                            productName:
                                (contract.productDescription != null &&
                                    contract.productDescription!
                                        .trim()
                                        .isNotEmpty)
                                ? contract.productDescription!.trim()
                                : 'سلع مشتراة بالتقسيط',
                            color: '',
                            size: '',
                            qty: 1,
                            price: contract.totalPiasters,
                            lineTotal: contract.totalPiasters,
                          ),
                        ],
                      );

                      final customerResult = await getIt<CustomerRepository>()
                          .getCustomerById(contract.customerId);
                      final customer = customerResult.fold(
                        (_) => null,
                        (c) => c,
                      );

                      await ReceiptPdfService.printInstallmentContractReceipt(
                        invoice: invoice,
                        contract: contract,
                        schedule: state.schedule,
                        customer: customer,
                      );
                    },
                  );
                },
              ),
              IconButton(
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: AppColors.onSurface,
                ),
                tooltip: 'تحديث',
                onPressed: () => cubit.refresh(),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: BlocConsumer<InstallmentDetailCubit, InstallmentDetailState>(
            listener: (context, state) {
              if (state.errorMessage != null &&
                  state.errorMessage!.isNotEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(state.errorMessage!),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            },
            builder: (context, state) {
              if (state.status == InstallmentDetailStatus.loading) {
                return const Center(child: CircularProgressIndicator());
              }

              if (state.status == InstallmentDetailStatus.error ||
                  state.contract == null) {
                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Colors.red,
                        size: 48,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'خطأ: ${state.errorMessage ?? "تعذر تحميل تفاصيل العقد"}',
                        style: TextStyle(fontFamily: 'Cairo', fontSize: 14),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () => cubit.load(),
                        child: const Text('إعادة المحاولة'),
                      ),
                    ],
                  ),
                );
              }

              final contract = state.contract!;
              final now = DateTime.now();
              final computedStatus = contract.statusAt(now);
              final canPay =
                  computedStatus == 'active' ||
                  computedStatus == 'overdue' ||
                  computedStatus == 'legal_case';

              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1200),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Header KPI & Customer Overview Card
                        _buildHeaderCard(
                          context,
                          cubit,
                          contract,
                          state.customerName,
                          computedStatus,
                          state.payments,
                          state.schedule,
                        ),
                        const SizedBox(height: 16),

                        // Actions Bar
                        _buildActionsBar(
                          context,
                          cubit,
                          state,
                          contract,
                          canPay,
                        ),
                        const SizedBox(height: 20),

                        // Schedule Table Section
                        _buildScheduleSection(
                          context,
                          state.allocations,
                          contract,
                        ),
                        const SizedBox(height: 20),

                        // Payments Log Section
                        _buildPaymentsLogSection(context, state.payments),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(
    BuildContext context,
    InstallmentDetailCubit cubit,
    CustomerInstallmentEntity contract,
    String? customerName,
    String computedStatus,
    List<InstallmentPaymentEntity> payments,
    List<InstallmentScheduleEntry> schedule,
  ) {
    final displayName =
        customerName ?? 'عميل #${contract.customerId.substring(0, 8)}';
    final startStr = DateFormat('yyyy/MM/dd').format(contract.startDate);
    final firstDueDate = schedule.isNotEmpty
        ? schedule.first.dueDate
        : InstallmentCalculator.addInstallmentInterval(
            contract.startDate,
            1,
            intervalDays: contract.intervalDays,
          );
    final firstDueStr = DateFormat('yyyy/MM/dd').format(firstDueDate);
    final endStr = DateFormat('yyyy/MM/dd').format(contract.endDate);

    // Total cash actually paid across down payment and installments (excluding waived interest)
    final totalWaivedPiasters = payments
        .where(
          (p) =>
              p.receiptNumber == 'INTEREST_WAIVER' ||
              p.paymentMethod == 'waiver',
        )
        .fold<int>(0, (sum, p) => sum + p.amountPiasters);
    final totalPaidPiasters = payments
        .where(
          (p) =>
              p.receiptNumber != 'INTEREST_WAIVER' &&
              p.paymentMethod != 'waiver',
        )
        .fold<int>(0, (sum, p) => sum + p.amountPiasters);
    final totalScheduledPiasters = schedule.fold<int>(
      0,
      (sum, e) => sum + e.amountPiasters,
    );
    final hasEarlySettlement = payments.any(
      (p) => p.receiptNumber == 'EARLY_SETTLEMENT',
    );
    final totalContractObligation =
        contract.downPaymentPiasters + totalScheduledPiasters;

    // Progress calculation: when !hasEarlySettlement, totalContractObligation is already net of waiver
    final progressNumerator = hasEarlySettlement
        ? (totalPaidPiasters + totalWaivedPiasters)
        : totalPaidPiasters;
    final progress = totalContractObligation > 0
        ? (progressNumerator / totalContractObligation).clamp(0.0, 1.0)
        : 0.0;
    final percentDisplay = (progress * 100).toInt();

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Customer & Status Row
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.person_rounded,
                  color: AppColors.primary,
                  size: 28,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: getIt.isRegistered<CustomerRepository>()
                                ? () async {
                                    final res = await getIt<CustomerRepository>()
                                        .getCustomerById(contract.customerId);
                                    if (!context.mounted) return;
                                    final cust = res.fold((_) => null, (c) => c);
                                    if (cust != null) {
                                      await showCustomerProfileDialog(
                                        context,
                                        customer: cust,
                                      );
                                    }
                                  }
                                : null,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    displayName,
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontWeight: FontWeight.bold,
                                      fontSize: 22,
                                      color: AppColors.onSurface,
                                    ),
                                  ),
                                ),
                                if (getIt.isRegistered<CustomerRepository>()) ...[
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.open_in_new_rounded,
                                    size: 16,
                                    color: AppColors.primary,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        if (getIt.isRegistered<InvoicesRepository>())
                          FutureBuilder<InvoiceDetailsEntity?>(
                            future: getIt<InvoicesRepository>()
                                .getInvoiceById(contract.saleId)
                                .then((r) => r.fold((_) => null, (i) => i)),
                            builder: (ctx, snap) {
                              final invoice = snap.data;
                              if (invoice == null) return const SizedBox.shrink();
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: TextButton.icon(
                                  key: const Key('installment_view_invoice_btn'),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(
                                    Icons.receipt_long_rounded,
                                    size: 15,
                                  ),
                                  label: const Text(
                                    'عرض الفاتورة',
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  onPressed: () {
                                    showDialog<void>(
                                      context: ctx,
                                      builder: (_) =>
                                          InvoiceDetailsDialog(invoice: invoice),
                                    );
                                  },
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    if (cubit.state.creditAssessment != null) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: _buildCreditScoreChip(cubit.state.creditAssessment!),
                      ),
                    ],
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'عقد تقسيط رقم: #${contract.id.substring(0, 8).toUpperCase()}',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        if (cubit.state.customerPhone != null &&
                            cubit.state.customerPhone!.isNotEmpty)
                          _buildCopyablePhoneLabel(
                            context,
                            label: 'هاتف العميل',
                            phone: cubit.state.customerPhone!,
                          ),
                        if (contract.secondaryPhone != null &&
                            contract.secondaryPhone!.trim().isNotEmpty)
                          _buildCopyablePhoneLabel(
                            context,
                            label: 'رقم إضافي',
                            phone: contract.secondaryPhone!.trim(),
                          ),
                        if (contract.guarantorName != null &&
                            contract.guarantorName!.trim().isNotEmpty)
                          Text(
                            'الضامن: ${contract.guarantorName!.trim()}',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        if (contract.guarantorPhone != null &&
                            contract.guarantorPhone!.trim().isNotEmpty)
                          _buildCopyablePhoneLabel(
                            context,
                            label: 'هاتف الضامن',
                            phone: contract.guarantorPhone!.trim(),
                          ),
                        if (contract.productDescription != null &&
                            contract.productDescription!.trim().isNotEmpty)
                          Text(
                            'السلعة: ${contract.productDescription!.trim()}',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary,
                            ),
                          ),
                        if (contract.contractNotes != null &&
                            contract.contractNotes!.trim().isNotEmpty)
                          Text(
                            'ملاحظات: ${contract.contractNotes!.trim()}',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _openEditContactInfoDialog(
                            context,
                            cubit,
                            contract,
                          ),
                          icon: const Icon(Icons.edit_note_rounded, size: 16),
                          label: const Text(
                            'بيانات العقد والسلعة والضامن',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _buildBadge(computedStatus),
            ],
          ),
          const SizedBox(height: 20),

          // Progress Bar with summary
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFF3F4F6)),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'نسبة السداد: $percentDisplay%',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        totalWaivedPiasters > 0
                            ? '${Money(totalPaidPiasters).toDisplay()} ج.م مسدد + ${Money(totalWaivedPiasters).toDisplay()} ج.م ${payments.any((p) => p.receiptNumber == 'EARLY_SETTLEMENT') ? 'إعفاء سداد مبكر' : 'خصم سماح / جبر'}'
                            : '${Money(totalPaidPiasters).toDisplay()} ج.م مسدد من إجمالي ${Money(totalContractObligation).toDisplay()} ج.م',
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: Colors.grey.shade200,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Promissory Note status banner
          _buildPromissoryNoteBanner(context, cubit, contract),
          const SizedBox(height: 20),

          // 4 Metric Stat Cards
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth > 850;
              final card1 = _buildMetricCard(
                title: 'الإجمالي بالتقسيط',
                value: '${Money(totalContractObligation).toDisplay()} ج.م',
                icon: Icons.receipt_long_rounded,
                iconColor: AppColors.onSurfaceVariant,
              );
              final card2 = _buildMetricCard(
                title: 'الدفعة المقدمة',
                value: '${Money(contract.downPaymentPiasters).toDisplay()} ج.م',
                icon: Icons.payments_outlined,
                iconColor: AppColors.onSurfaceVariant,
              );
              final card3 = _buildMetricCard(
                title: 'المدفوع حتى الآن',
                value: '${Money(totalPaidPiasters).toDisplay()} ج.م',
                icon: Icons.check_circle_outline_rounded,
                iconColor: AppColors.success,
                valueColor: AppColors.success,
              );
              final card4 = _buildMetricCard(
                title: 'المتبقي',
                value: '${Money(contract.remainingPiasters).toDisplay()} ج.م',
                icon: Icons.pending_actions_rounded,
                iconColor: AppColors.warning,
                valueColor: AppColors.warning,
              );

              if (isWide) {
                return Row(
                  children: [
                    Expanded(child: card1),
                    const SizedBox(width: 12),
                    Expanded(child: card2),
                    const SizedBox(width: 12),
                    Expanded(child: card3),
                    const SizedBox(width: 12),
                    Expanded(child: card4),
                  ],
                );
              } else {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: card1),
                        const SizedBox(width: 12),
                        Expanded(child: card2),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: card3),
                        const SizedBox(width: 12),
                        Expanded(child: card4),
                      ],
                    ),
                  ],
                );
              }
            },
          ),
          const SizedBox(height: 20),

          // Metadata Chips Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Wrap(
              spacing: 24,
              runSpacing: 10,
              alignment: WrapAlignment.start,
              children: [
                _buildMetaItem(
                  Icons.calendar_today_rounded,
                  'تاريخ الشراء (المقدم)',
                  startStr,
                ),
                _buildMetaItem(
                  Icons.event_note_rounded,
                  'تاريخ أول قسط',
                  firstDueStr,
                ),
                _buildMetaItem(
                  Icons.event_available_rounded,
                  'تاريخ آخر قسط',
                  endStr,
                ),
                _buildMetaItem(
                  Icons.receipt_long_rounded,
                  'أصل الفاتورة (قبل التقسيط)',
                  '${Money(contract.totalPiasters).toDisplay()} ج.م',
                ),
                _buildMetaItem(
                  Icons.schedule_rounded,
                  'عدد الأقساط والدورية',
                  '${contract.durationMonths} قسط (${InstallmentCalculator.formatIntervalLabel(contract.intervalDays)})',
                ),
                _buildMetaItem(
                  Icons.timelapse_rounded,
                  contract.intervalDays > 0
                      ? 'قيمة القسط (${InstallmentCalculator.formatIntervalLabel(contract.intervalDays)})'
                      : 'القسط الشهري التقديري',
                  '${Money(contract.monthlyAmountPiasters).toDisplay()} ج.م',
                ),
                _buildMetaItem(
                  Icons.percent_rounded,
                  'نسبة وزيادة التقسيط',
                  () {
                    if (contract.interestBp <= 0) {
                      return '0% (بسعر الكاش)';
                    }
                    final pct = contract.interestBp / 100.0;
                    final pctStr = pct == pct.roundToDouble()
                        ? '${pct.toInt()}%'
                        : '${pct.toStringAsFixed(2)}%';
                    final interestAmt =
                        (contract.principalPiasters *
                                contract.interestBp /
                                10000)
                            .round();
                    return '$pctStr (${Money(interestAmt).toDisplay()} ج.م)';
                  }(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String value,
    required IconData icon,
    required Color iconColor,
    Color? valueColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: iconColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: AppColors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    value,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: valueColor ?? AppColors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaItem(IconData icon, String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: Colors.grey.shade600),
        const SizedBox(width: 6),
        Text(
          '$label: ',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12,
            color: Colors.grey.shade600,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: AppColors.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _buildActionsBar(
    BuildContext context,
    InstallmentDetailCubit cubit,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
    bool canPay,
  ) {
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      children: [
        if (canPay && contract.status != 'legal_case')
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.payment_rounded, size: 20),
            label: const Text(
              'تسجيل دفعة جديدة',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            onPressed: () async {
              final saved = await showRecordPaymentDialog(
                context,
                contractId: contract.id,
              );
              if (saved == true && context.mounted) {
                await cubit.refresh();
                if (!context.mounted) return;
                final updated = cubit.state.contract;
                if (updated != null &&
                    updated.remainingPiasters <= 0 &&
                    !updated.promissoryNoteDelivered &&
                    updated.hasPromissoryNote) {
                  final result = await showPromissoryNoteDeliveryDialog(
                    context,
                    customerName: cubit.state.customerName,
                  );
                  if (result != null && context.mounted) {
                    await cubit.markPromissoryNoteDelivered(
                      result != PromissoryNoteDeliveryResult.inSafe,
                      hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
                    );
                  }
                }
              }
            },
          ),
        if (canPay)
          Builder(
            builder: (context) {
              final pending =
                  state.allocations.where((a) => !a.isPaid).toList();
              final nextAlloc = pending.isNotEmpty ? pending.first : null;
              final now = DateTime.now();
              final today = DateTime(now.year, now.month, now.day);
              final isOverdue = nextAlloc != null
                  ? today.isAfter(
                      DateTime(
                        nextAlloc.entry.dueDate.year,
                        nextAlloc.entry.dueDate.month,
                        nextAlloc.entry.dueDate.day,
                      ),
                    )
                  : contract.statusAt(now) == 'overdue';
              return OutlinedButton.icon(
                key: const Key('installment_whatsapp_reminder_btn'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF16A34A),
                  side: const BorderSide(color: Color(0xFF16A34A)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.chat_rounded, size: 20),
                label: Text(
                  isOverdue ? 'تذكير واتساب' : 'تذكير بموعد القسط',
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                onPressed: () => _sendWhatsAppReminder(context, state, contract),
              );
            },
          ),
        OutlinedButton.icon(
          key: const Key('installment_short_statement_btn'),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.onSurface,
            side: const BorderSide(color: AppColors.outlineVariant),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const Icon(Icons.summarize_outlined, size: 20),
          label: const Text(
            'طباعة كشف حساب',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          onPressed: () => _printShortStatement(context, state, contract),
        ),
        if (canPay ||
            (contract.status != 'cancelled' &&
                contract.status != 'completed' &&
                contract.status != 'written_off' &&
                contract.status != 'cancelled_bad_debt' &&
                contract.status != 'legal_case'))
          PopupMenuButton<String>(
            key: const Key('installment_more_actions_menu'),
            onSelected: (action) {
              switch (action) {
                case 'early_settle':
                  _openEarlySettlementDialog(context, cubit, state, contract);
                  break;
                case 'reschedule':
                  _openRescheduleDialog(context, cubit, state, contract);
                  break;
                case 'waiver':
                  _openWaiverDiscountDialog(context, cubit, contract);
                  break;
                case 'legal':
                  _confirmToggleLegalCase(context, cubit, true);
                  break;
                case 'cancel':
                  _confirmCancelContract(context, cubit);
                  break;
              }
            },
            itemBuilder: (ctx) => [
              if (canPay && contract.status != 'legal_case')
                const PopupMenuItem<String>(
                  value: 'early_settle',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.bolt_rounded, size: 20),
                    title: Text(
                      'سداد مبكر / تسوية',
                      style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    ),
                  ),
                ),
              if (canPay)
                const PopupMenuItem<String>(
                  value: 'waiver',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.discount_outlined, size: 20),
                    title: Text(
                      'خصم سماح / جبر',
                      style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    ),
                  ),
                ),
              if (canPay && contract.status != 'legal_case')
                const PopupMenuItem<String>(
                  value: 'reschedule',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.event_repeat_rounded, size: 20),
                    title: Text(
                      'تمديد المدة / إعادة جدولة',
                      style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    ),
                  ),
                ),
              if (contract.status != 'cancelled' &&
                  contract.status != 'completed' &&
                  contract.status != 'written_off' &&
                  contract.status != 'cancelled_bad_debt' &&
                  contract.status != 'legal_case') ...[
                const PopupMenuItem<String>(
                  value: 'legal',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.gavel_rounded, size: 20),
                    title: Text(
                      'تحويل لإجراء قانوني',
                      style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    ),
                  ),
                ),
                const PopupMenuItem<String>(
                  value: 'cancel',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.cancel_outlined, size: 20),
                    title: Text(
                      'إلغاء العقد',
                      style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    ),
                  ),
                ),
              ],
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outlineVariant),
                borderRadius: BorderRadius.circular(12),
                color: Colors.white,
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.more_horiz_rounded, size: 20),
                  SizedBox(width: 6),
                  Text(
                    'إجراءات أخرى',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  SizedBox(width: 4),
                  Icon(Icons.arrow_drop_down_rounded, size: 20),
                ],
              ),
            ),
          ),
        if (contract.status == 'legal_case') ...[
          // Option 1: تحصيل وتسوية قضائية (تم التخليص)
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.success,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.gavel_rounded, size: 20),
            label: const Text(
              'تحصيل وتسوية قضائية (تم التخليص)',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            onPressed: () =>
                _openJudicialSettlementDialog(context, cubit, state, contract),
          ),

          // Option 2: إثبات تهرب / إعدام دين
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.error,
              side: BorderSide(color: AppColors.error.withValues(alpha: 0.5)),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.block_rounded, size: 20),
            label: const Text(
              'إثبات تهرب / إعدام دين',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            onPressed: () => _confirmBadDebtWriteOff(context, cubit, contract),
          ),

          // Option 3: إلغاء الإجراء القانوني (إعادة لنشط)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.onSurface,
              side: const BorderSide(color: AppColors.outlineVariant),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.undo_rounded, size: 20),
            label: const Text(
              'إلغاء الإجراء القانوني (إعادة لنشط)',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            onPressed: () => _confirmToggleLegalCase(context, cubit, false),
          ),
        ],
      ],
    );
  }

  Future<void> _openEarlySettlementDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
  ) async {
    final facade = getIt<InstallmentsFacade>();
    final plansResult = await facade.listPlans();
    final activePlans = plansResult
        .getOrElse(() => [])
        .where((p) => p.isActive)
        .toList();

    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await getIt<FeatureGate>().getMeta('installments.pin.require')) !=
              '0';

    if (!context.mounted) return;

    final submission = await showDialog<EarlySettlementSubmission>(
      context: context,
      barrierDismissible: false,
      builder: (_) => EarlySettlementDialog(
        contract: contract,
        totalContractInterestPiasters: state.totalContractInterestPiasters,
        paidTowardsScheduleCashPiasters: state.paidTowardsScheduleCashPiasters,
        activePlans: activePlans,
        isPinRequired: isPinRequired,
      ),
    );

    if (submission == null || !context.mounted) return;

    final ok = await cubit.settleEarly(
      waivedInterestPiasters: submission.waivedInterestPiasters,
      paymentMethod: submission.paymentMethod,
      pin: submission.pin,
      notes: submission.notes,
      settledAt: submission.settledAt,
    );

    if (ok && context.mounted) {
      final result = await showPromissoryNoteDeliveryDialog(
        context,
        customerName: state.customerName,
      );
      if (result != null && context.mounted) {
        await cubit.markPromissoryNoteDelivered(
          result != PromissoryNoteDeliveryResult.inSafe,
          hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
        );
      }

      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.teal.shade700,
          content: Text(
            'تم إغلاق العقد بالتسوية المبكرة بنجاح — سداد: ${Money(submission.settlementAmountPiasters).toDisplay()} ج.م | إعفاء سداد مبكر: ${Money(submission.waivedInterestPiasters).toDisplay()} ج.م',
          ),
        ),
      );
    }
  }

  Future<void> _openRescheduleDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
  ) async {
    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await getIt<FeatureGate>().getMeta('installments.pin.require')) !=
              '0';

    if (!context.mounted) return;

    final preservedCount = state.allocations
        .where((a) => a.totalPaidPiasters > 0)
        .length;

    final submission = await showDialog<RescheduleInstallmentSubmission>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RescheduleInstallmentDialog(
        contract: contract,
        preservedPaidCount: preservedCount,
        isPinRequired: isPinRequired,
      ),
    );

    if (submission == null || !context.mounted) return;

    final ok = await cubit.rescheduleContract(
      newInstallmentsCount: submission.newInstallmentsCount,
      newIntervalDays: submission.newIntervalDays,
      newFirstDueDate: submission.newFirstDueDate,
      extensionFeePiasters: submission.extensionFeePiasters,
      notes: submission.notes,
      pin: submission.pin,
    );

    if (ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.teal.shade700,
          content: Text(
            'تم تمديد العقد وإعادة جدولة المتبقي على ${submission.newInstallmentsCount} قسط بنجاح',
            style: const TextStyle(fontFamily: 'Cairo'),
          ),
        ),
      );
    }
  }

  Future<void> _sendWhatsAppReminder(
    BuildContext context,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
  ) async {
    String? primaryPhone;
    String customerName = state.customerName ?? 'عميلنا العزيز';
    if (getIt.isRegistered<CustomerRepository>()) {
      final res = await getIt<CustomerRepository>().getCustomerById(
        contract.customerId,
      );
      res.fold((_) {}, (c) {
        primaryPhone = c?.phone;
        if (c != null && c.name.trim().isNotEmpty) customerName = c.name;
      });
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
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
          children: recipients
              .map(
                (r) => SimpleDialogOption(
                  onPressed: () => Navigator.of(ctx).pop(r),
                  child: Row(
                    children: [
                      Icon(
                        r.isGuarantor
                            ? Icons.verified_user_outlined
                            : Icons.person_outline,
                        color: const Color(0xFF16A34A),
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              r.label,
                              style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              r.phone,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade600,
                              ),
                            ),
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

    final pending = state.allocations.where((a) => !a.isPaid).toList();
    final nextAlloc = pending.isNotEmpty ? pending.first : null;
    final now = DateTime.now();
    final isOverdue = nextAlloc != null
        ? DateTime(now.year, now.month, now.day).isAfter(
            DateTime(
              nextAlloc.entry.dueDate.year,
              nextAlloc.entry.dueDate.month,
              nextAlloc.entry.dueDate.day,
            ),
          )
        : contract.statusAt(now) == 'overdue';

    final dueDate = nextAlloc?.entry.dueDate ?? contract.nextDueDate;
    final isUpcomingSoon =
        !isOverdue &&
        dueDate != null &&
        InstallmentWhatsAppHelper.isDueSoon(dueDate, now: now);

    final totalContractObligation =
        contract.downPaymentPiasters +
        state.schedule.fold<int>(0, (sum, e) => sum + e.amountPiasters);
    final uri = InstallmentWhatsAppHelper.buildWhatsAppUri(
      phone: chosen.phone,
      storeName: storeName,
      customerName: customerName,
      dueAmountPiasters:
          nextAlloc?.remainingPiasters ?? contract.monthlyAmountPiasters,
      dueDate: dueDate,
      isOverdue: isOverdue,
      isUpcomingSoon: isUpcomingSoon,
      overduePiasters: isOverdue
          ? (nextAlloc?.remainingPiasters ?? contract.remainingPiasters)
          : null,
      isGuarantor: chosen.isGuarantor,
      guarantorName: chosen.guarantorName,
      totalContractObligationPiasters: totalContractObligation,
    );

    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Future<void> _openEditContactInfoDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    CustomerInstallmentEntity contract,
  ) async {
    final savedGuarantors = await cubit.getSavedGuarantors(
      customerId: contract.customerId,
    );
    if (!context.mounted) return;
    final customerNameCtrl = TextEditingController(
      text: cubit.state.customerName ?? '',
    );
    final customerPhoneCtrl = TextEditingController(
      text: cubit.state.customerPhone ?? '',
    );
    final productDescCtrl = TextEditingController(
      text: contract.productDescription ?? '',
    );
    final notesCtrl = TextEditingController(text: contract.contractNotes ?? '');
    final secPhoneCtrl = TextEditingController(
      text: contract.secondaryPhone ?? '',
    );
    final gNameCtrl = TextEditingController(text: contract.guarantorName ?? '');
    final gPhoneCtrl = TextEditingController(
      text: contract.guarantorPhone ?? '',
    );
    String? customerNameError;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text(
            'بيانات العقد والسلعة والضامن',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: customerNameCtrl,
                    decoration: InputDecoration(
                      labelText: 'اسم العميل *',
                      prefixIcon: const Icon(Icons.person_rounded),
                      border: const OutlineInputBorder(),
                      errorText: customerNameError,
                    ),
                    onChanged: (_) {
                      if (customerNameError != null) {
                        setDialogState(() => customerNameError = null);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: customerPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'هاتف العميل الأساسي',
                      prefixIcon: Icon(Icons.phone_rounded),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'تعديل الاسم أو الهاتف الأساسي يحدّث ملف العميل في النظام بالكامل',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 11,
                      color: Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: productDescCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم المنتج / بيان السلعة (اختياري)',
                      hintText: 'مثال: تكييف كاريير 1.5 حصان / طقم ملابس...',
                      prefixIcon: Icon(Icons.inventory_2_outlined),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظات العقد (اختياري)',
                      prefixIcon: Icon(Icons.notes_rounded),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: secPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'رقم هاتف إضافي للعميل (اختياري)',
                      prefixIcon: Icon(Icons.phone_android_rounded),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (savedGuarantors.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'اختيار من الضامنين المسجلين سابقاً:',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: savedGuarantors.take(8).map((g) {
                        final label = g.phone.isNotEmpty
                            ? '${g.name} (${g.phone})'
                            : g.name;
                        return ActionChip(
                          avatar: const Icon(
                            Icons.verified_user_outlined,
                            size: 14,
                          ),
                          label: Text(
                            label,
                            style: const TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 11,
                            ),
                          ),
                          onPressed: () {
                            gNameCtrl.text = g.name;
                            gPhoneCtrl.text = g.phone;
                          },
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: gNameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم الضامن (اختياري)',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: gPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'رقم هاتف الضامن (اختياري)',
                      prefixIcon: Icon(Icons.verified_user_outlined),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
            ),
            ElevatedButton(
              onPressed: () {
                if (customerNameCtrl.text.trim().isEmpty) {
                  setDialogState(() {
                    customerNameError = 'اسم العميل لا يمكن أن يكون فارغاً';
                  });
                  return;
                }
                Navigator.of(ctx).pop(true);
              },
              child: const Text(
                'حفظ',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (saved == true && context.mounted) {
      final customerUpdated = await cubit.updateCustomerPrimaryContact(
        name: customerNameCtrl.text.trim(),
        phone: customerPhoneCtrl.text.trim(),
      );
      if (customerUpdated && context.mounted) {
        await cubit.updateContractContactInfo(
          secondaryPhone: secPhoneCtrl.text.trim(),
          guarantorName: gNameCtrl.text.trim(),
          guarantorPhone: gPhoneCtrl.text.trim(),
          productDescription: productDescCtrl.text.trim(),
          contractNotes: notesCtrl.text.trim(),
        );
      }
    }
    customerNameCtrl.dispose();
    customerPhoneCtrl.dispose();
    productDescCtrl.dispose();
    notesCtrl.dispose();
    secPhoneCtrl.dispose();
    gNameCtrl.dispose();
    gPhoneCtrl.dispose();
  }

  Widget _buildCopyablePhoneLabel(
    BuildContext context, {
    required String label,
    required String phone,
  }) {
    return Tooltip(
      message: 'اضغط لنسخ الرقم',
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () {
          Clipboard.setData(ClipboardData(text: phone));
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(
                content: Text('تم نسخ الرقم'),
                duration: Duration(seconds: 2),
              ),
            );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.copy_rounded, size: 12, color: Colors.grey.shade600),
              const SizedBox(width: 4),
              Text(
                '$label: $phone',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCreditScoreChip(CustomerCreditAssessment assessment) {
    final (Color color, IconData icon) = switch (assessment.tier) {
      CustomerCreditTier.reliable => (
          AppColors.success,
          Icons.verified_rounded,
        ),
      CustomerCreditTier.occasionalDelay => (
          AppColors.warning,
          Icons.schedule_rounded,
        ),
      CustomerCreditTier.highRisk => (
          AppColors.error,
          Icons.warning_amber_rounded,
        ),
      CustomerCreditTier.newCustomer => (
          AppColors.onSurfaceVariant,
          Icons.person_add_alt_1_rounded,
        ),
    };
    return Container(
      key: const Key('installment_credit_score_chip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${assessment.badgeLabel}: ${assessment.reasonSummary}',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  double? _parseFlexibleDouble(String raw) {
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    final sb = StringBuffer();
    for (final ch in raw.trim().split('')) {
      final idx = arabic.indexOf(ch);
      if (idx >= 0) {
        sb.write(idx);
      } else if (ch == '٫' || ch == '،') {
        sb.write('.');
      } else {
        sb.write(ch);
      }
    }
    return double.tryParse(sb.toString());
  }

  Future<void> _openWaiverDiscountDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    CustomerInstallmentEntity contract,
  ) async {
    final amountCtrl = TextEditingController();
    final reasonCtrl = TextEditingController(text: 'خصم سماح / جبر مبلغ');
    final pinCtrl = TextEditingController();
    final unpaidCount = cubit.state.allocations
        .where((a) => !a.isPaid && a.remainingPiasters > 0)
        .length;
    final autoSettings = getIt.isRegistered<InstallmentAutomationSettingsService>()
        ? await getIt<InstallmentAutomationSettingsService>().load()
        : InstallmentAutomationSettingsService.currentOrDefault;
    if (!context.mounted) return;
    var fromLastOnly =
        autoSettings.waiverBehavior == InstallmentWaiverBehavior.fromLast;
    var showWaiverOverride = false;
    String? err;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text(
            'خصم سماح / جبر مبلغ من المتبقي',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'المتبقي الحالي: ${Money(contract.remainingPiasters).toDisplay()} ج.م (لا يدخل الدرج)',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: Colors.grey.shade700,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amountCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'مبلغ الخصم (ج.م)',
                    prefixIcon: Icon(Icons.discount_outlined),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  decoration: const InputDecoration(
                    labelText: 'السبب',
                    prefixIcon: Icon(Icons.notes_rounded),
                    border: OutlineInputBorder(),
                  ),
                ),
                if (unpaidCount > 1) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          fromLastOnly
                              ? 'تلقائياً حسب إعدادات المحل: خصم من آخر قسط للخلف'
                              : 'تلقائياً حسب إعدادات المحل: توزيع على الأقساط المتبقية',
                          style: const TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 11.5,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const Key('toggle_waiver_override_btn'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => setDlgState(
                          () => showWaiverOverride = !showWaiverOverride,
                        ),
                        child: Text(
                          showWaiverOverride
                              ? 'إخفاء'
                              : 'تغيير الأسلوب لهذه المرة',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                  if (showWaiverOverride) ...[
                    const SizedBox(height: 6),
                    SegmentedButton<bool>(
                      key: const Key('waiver_mode_selector'),
                      segments: const [
                        ButtonSegment<bool>(
                          value: false,
                          label: Text(
                            'توزيع على الأقساط المتبقية',
                            style: TextStyle(fontFamily: 'Cairo', fontSize: 11),
                          ),
                        ),
                        ButtonSegment<bool>(
                          value: true,
                          label: Text(
                            'خصم من آخر قسط للخلف',
                            style: TextStyle(fontFamily: 'Cairo', fontSize: 11),
                          ),
                        ),
                      ],
                      selected: {fromLastOnly},
                      onSelectionChanged: (sel) {
                        if (sel.isNotEmpty) {
                          setDlgState(() => fromLastOnly = sel.first);
                        }
                      },
                    ),
                  ],
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'الرقم السري (PIN) للمدير',
                    prefixIcon: Icon(Icons.lock_outline_rounded),
                    border: OutlineInputBorder(),
                  ),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    err!,
                    style: const TextStyle(
                      fontFamily: 'Cairo',
                      color: AppColors.error,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
            ),
            ElevatedButton(
              onPressed: () {
                final val = _parseFlexibleDouble(amountCtrl.text) ?? 0;
                final piasters = (val * 100).round();
                if (piasters <= 0 || piasters > contract.remainingPiasters) {
                  setDlgState(
                    () => err = 'أدخل مبلغاً أكبر من 0 ولا يتجاوز المتبقي',
                  );
                  return;
                }
                Navigator.of(ctx).pop(true);
              },
              child: const Text(
                'تطبيق الخصم',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final val = _parseFlexibleDouble(amountCtrl.text) ?? 0;
    final piasters = (val * 100).round();
    final rawReason = reasonCtrl.text.trim();
    final reason = (unpaidCount > 1 && fromLastOnly)
        ? (rawReason.isEmpty
              ? '[WAIVER_FROM_LAST]'
              : '$rawReason [WAIVER_FROM_LAST]')
        : rawReason;
    final pin = pinCtrl.text.trim();
    amountCtrl.dispose();
    reasonCtrl.dispose();
    pinCtrl.dispose();

    if (confirmed == true && piasters > 0 && context.mounted) {
      final ok = await cubit.applyWaiverDiscount(
        waiverPiasters: piasters,
        reason: reason,
        pin: pin,
      );
      if (ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تم خصم ${Money(piasters).toDisplay()} ج.م سماح بنجاح',
              style: const TextStyle(fontFamily: 'Cairo'),
            ),
          ),
        );
      }
    }
  }

  Future<void> _openDeferInstallmentDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    InstallmentScheduleAllocation alloc,
  ) async {
    final entry = alloc.entry;
    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await getIt<FeatureGate>().getMeta('installments.pin.require')) !=
              '0';
    if (!context.mounted) return;

    final submission = await showDialog<DeferInstallmentSubmission>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DeferInstallmentDialog(
        entry: entry,
        isPinRequired: isPinRequired,
        isPartiallyPaid: alloc.isPartiallyPaid,
        paidPiasters: alloc.totalPaidPiasters,
      ),
    );
    if (submission == null || !context.mounted) return;

    final ok = await cubit.deferInstallment(
      installmentNumber: entry.installmentNumber,
      mode: submission.mode,
      reason: submission.reason,
      pin: submission.pin,
      customDueDate: submission.customDueDate,
    );
    if (ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.teal.shade700,
          content: Text(
            'تم ترحيل القسط #${entry.installmentNumber} وتحديث مواعيد العقد بنجاح',
            style: const TextStyle(fontFamily: 'Cairo'),
          ),
        ),
      );
    }
  }

  Future<void> _printShortStatement(
    BuildContext context,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
  ) async {
    String? phone = state.customerPhone;
    String customerName = state.customerName ?? 'عميل';
    if (getIt.isRegistered<CustomerRepository>()) {
      final res = await getIt<CustomerRepository>().getCustomerById(
        contract.customerId,
      );
      res.fold((_) {}, (c) {
        phone = c?.phone;
        if (c != null && c.name.trim().isNotEmpty) customerName = c.name;
      });
    }

    await ReceiptPdfService.printInstallmentShortStatement(
      contract: contract,
      allocations: state.allocations,
      customerName: customerName,
      customerPhone: phone,
    );
  }

  void _confirmCancelContract(
    BuildContext context,
    InstallmentDetailCubit cubit,
  ) async {
    final featureGate = getIt<FeatureGate>();
    final isAdmin = await featureGate.isCurrentUserAdmin();
    if (!context.mounted) return;

    if (!isAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('غير مصرح: إلغاء عقود التقسيط متاح للمدير فقط'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await featureGate.getMeta('installments.pin.require')) != '0';
    var hasPin =
        !isPinRequired ||
        (getIt.isRegistered<ManagerPinService>()
            ? await getIt<ManagerPinService>().isPinSet()
            : true);
    if (!context.mounted) return;

    final pinController = TextEditingController();
    final reasonController = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Text(
            'تأكيد إلغاء العقد',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'هل أنت متأكد من رغبتك في إلغاء هذا العقد؟ لن يمكن تسجيل دفعات جديدة عليه بعد الإلغاء.',
                  style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: AppColors.warning,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'ملاحظة: إلغاء العقد يوقف الأقساط المتبقية فقط؛ في حال رد مبالغ نقدية أو استرجاع بضاعة يرجى تسجيلها من الفواتير/المرتجعات',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 11.5,
                            color: AppColors.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: reasonController,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: 'سبب الإلغاء (اختياري)',
                    labelStyle: const TextStyle(fontFamily: 'Cairo'),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    prefixIcon: const Icon(Icons.note_alt_outlined),
                  ),
                ),
                if (isPinRequired) ...[
                  const SizedBox(height: 14),
                  if (!hasPin)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.error.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'لم يتم تعيين كلمة سر المدير (PIN) بعد. يمكنك تعيينها الآن:',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12,
                              color: AppColors.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            icon: const Icon(
                              Icons.lock_reset_rounded,
                              size: 16,
                            ),
                            label: const Text(
                              'تعيين كلمة سر المدير الآن',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 12,
                              ),
                            ),
                            onPressed: () async {
                              final savedPin = await _showSetManagerPinDialog(
                                dialogCtx,
                              );
                              if (savedPin != null && dialogCtx.mounted) {
                                setDlgState(() {
                                  hasPin = true;
                                  pinController.text = savedPin;
                                });
                              }
                            },
                          ),
                        ],
                      ),
                    )
                  else
                    TextField(
                      controller: pinController,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'الرقم السري للمدير (PIN)',
                        labelStyle: const TextStyle(fontFamily: 'Cairo'),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text(
                'رجوع',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  color: Colors.grey.shade700,
                ),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: (isPinRequired && !hasPin)
                  ? null
                  : () async {
                      final pin = isPinRequired
                          ? pinController.text.trim()
                          : '';
                      if (isPinRequired && pin.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('الرجاء إدخال الرقم السري للمدير'),
                          ),
                        );
                        return;
                      }
                      final reason = reasonController.text.trim();
                      Navigator.of(dialogCtx).pop();
                      final success = await cubit.cancelContract(
                        pin,
                        reason: reason.isEmpty ? null : reason,
                      );
                      if (success && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('تم إلغاء العقد بنجاح'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
              child: const Text(
                'تأكيد الإلغاء',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _showSetManagerPinDialog(BuildContext context) async {
    final pin1Ctrl = TextEditingController();
    final pin2Ctrl = TextEditingController();
    String? dlgErr;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text(
            'تعيين كلمة سر المدير (PIN)',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pin1Ctrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'الرقم السري الجديد',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pin2Ctrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'تأكيد الرقم السري',
                  border: OutlineInputBorder(),
                ),
              ),
              if (dlgErr != null) ...[
                const SizedBox(height: 8),
                Text(
                  dlgErr!,
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    color: Colors.red,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
            ),
            ElevatedButton(
              onPressed: () async {
                final p1 = pin1Ctrl.text.trim();
                final p2 = pin2Ctrl.text.trim();
                if (p1.length < 4 || p1.length > 12) {
                  setDlgState(
                    () => dlgErr = 'الرقم السري يجب أن يكون من 4 إلى 12 خانة',
                  );
                  return;
                }
                if (p1 != p2) {
                  setDlgState(() => dlgErr = 'كلمتا السر غير متطابقتين');
                  return;
                }
                String userId = 'admin';
                if (getIt.isRegistered<AuthLocalDataSource>()) {
                  final user = await getIt<AuthLocalDataSource>()
                      .getCachedUser();
                  userId = user?.id ?? 'admin';
                }
                final res = await getIt<ManagerPinService>().setPin(
                  pin: p1,
                  userId: userId,
                );
                if (!ctx.mounted) return;
                res.fold(
                  (f) => setDlgState(() => dlgErr = f.message),
                  (_) => Navigator.pop(ctx, p1),
                );
              },
              child: const Text(
                'حفظ',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScheduleSection(
    BuildContext context,
    List<InstallmentScheduleAllocation> allocations,
    CustomerInstallmentEntity contract,
  ) {
    final isContractCompleted =
        contract.status == 'completed' || contract.remainingPiasters <= 0;
    final today = DateTime.now();
    final todayDateOnly = DateTime(today.year, today.month, today.day);
    final paymentsList = context.read<InstallmentDetailCubit>().state.payments;
    final mergedRemainderByInstallment =
        <int, ({int piasters, bool toNext})>{};
    final hasMergeDeferrals = contract.deferrals.any(
      (d) =>
          d.mode == InstallmentDeferralMode.mergeRemainderIntoLast ||
          d.mode == InstallmentDeferralMode.mergeRemainderIntoNext,
    );
    if (hasMergeDeferrals) {
      for (var i = 0; i < contract.deferrals.length; i++) {
        final d = contract.deferrals[i];
        if (d.mode != InstallmentDeferralMode.mergeRemainderIntoLast &&
            d.mode != InstallmentDeferralMode.mergeRemainderIntoNext) {
          continue;
        }
        final beforeBuilt = InstallmentCalculator.buildScheduleWithReschedule(
          contract: contract.copyWith(deferrals: contract.deferrals.sublist(0, i)),
          payments: paymentsList,
        );
        final beforeEntry = beforeBuilt.schedule
            .where((e) => e.installmentNumber == d.installmentNumber)
            .firstOrNull;
        final afterAmount = allocations
            .where((a) => a.entry.installmentNumber == d.installmentNumber)
            .firstOrNull
            ?.entry
            .amountPiasters;
        final diff = (beforeEntry != null && afterAmount != null)
            ? (beforeEntry.amountPiasters - afterAmount)
            : 0;
        mergedRemainderByInstallment[d.installmentNumber] = (
          piasters: diff > 0 ? diff : 0,
          toNext: d.mode == InstallmentDeferralMode.mergeRemainderIntoNext,
        );
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.table_chart_rounded,
                        color: AppColors.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'جدول الأقساط والاستحقاقات',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          Text(
                            'أول قسط يبدأ الشهر التالي للشراء • أي زيادة عن القسط تُرحَّل تلقائياً لآخر قسط',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${allocations.length} أقساط مجدولة',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (contract.rescheduleInfo != null ||
              (contract.contractNotes != null &&
                  contract.contractNotes!.trim().isNotEmpty)) ...[
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF0F9FF),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (contract.rescheduleInfo != null)
                    Row(
                      children: [
                        Icon(
                          Icons.event_repeat_rounded,
                          size: 18,
                          color: AppColors.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'عقد مُعاد جدولته (${DateFormat('yyyy/MM/dd').format(contract.rescheduleInfo!.rescheduledAt)}): ${contract.rescheduleInfo!.preservedPaidEntries.length} أقساط مدفوعة محفوظة + ${contract.rescheduleInfo!.newInstallmentsCount} أقساط جديدة (${InstallmentCalculator.formatIntervalLabel(contract.rescheduleInfo!.newIntervalDays)})',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5,
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (contract.contractNotes != null &&
                      contract.contractNotes!.trim().isNotEmpty) ...[
                    if (contract.rescheduleInfo != null)
                      const SizedBox(height: 6),
                    Text(
                      contract.contractNotes!,
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 12,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (allocations.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  'لا يوجد جدول متاح لهذا العقد',
                  style: TextStyle(fontFamily: 'Cairo', color: Colors.grey),
                ),
              ),
            )
          else
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE5E7EB)),
              ),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowColor: WidgetStateProperty.all(
                    const Color(0xFFF8F9FC),
                  ),
                  headingTextStyle: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: AppColors.onSurface,
                  ),
                  dataTextStyle: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 13,
                    color: AppColors.onSurface,
                  ),
                  dataRowMinHeight: 52,
                  dataRowMaxHeight: double.infinity,
                  columnSpacing: 20,
                  horizontalMargin: 16,
                  columns: const [
                    DataColumn(label: Text('#')),
                    DataColumn(label: Text('تاريخ الاستحقاق')),
                    DataColumn(label: Text('قيمة القسط')),
                    DataColumn(label: Text('المدفوع / المرحّل')),
                    DataColumn(label: Text('المتبقي')),
                    DataColumn(label: Text('تاريخ السداد الفعلي')),
                    DataColumn(label: Text('الحالة')),
                    DataColumn(label: Text('إجراء')),
                  ],
                  rows: allocations.asMap().entries.map((mapEntry) {
                    final index = mapEntry.key;
                    final alloc = mapEntry.value;
                    final entry = alloc.entry;

                    final bool isPaid = isContractCompleted || alloc.isPaid;
                    final bool isExcessOnlyPartial =
                        !isPaid &&
                        alloc.paidFromExcessPiasters > 0 &&
                        alloc.paidRegularPiasters == 0;
                    final bool isPartiallyPaid =
                        !isPaid && alloc.isPartiallyPaid;
                    final dueDateOnly = DateTime(
                      entry.dueDate.year,
                      entry.dueDate.month,
                      entry.dueDate.day,
                    );
                    final bool isOverdue =
                        !isPaid && todayDateOnly.isAfter(dueDateOnly);

                    final String statusLabel;
                    final Color statusColor;
                    final Color statusBg;
                    final IconData statusIcon;

                    if (isPaid && alloc.isPaidOnlyFromExcess) {
                      statusLabel = 'مدفوع (ترحيل زيادة)';
                      statusColor = AppColors.success;
                      statusBg = const Color(0xFFF1F5F9);
                      statusIcon = Icons.fast_rewind_rounded;
                    } else if (isPaid) {
                      statusLabel = 'مدفوع';
                      statusColor = AppColors.success;
                      statusBg = const Color(0xFFECFDF5);
                      statusIcon = Icons.check_circle_rounded;
                    } else if (isContractCompleted) {
                      statusLabel = 'مكتمل (تمت التسوية)';
                      statusColor = AppColors.success;
                      statusBg = const Color(0xFFECFDF5);
                      statusIcon = Icons.task_alt_rounded;
                    } else if (isOverdue) {
                      statusLabel = isPartiallyPaid ? 'متأخر (جزئي)' : 'متأخر';
                      statusColor = AppColors.error;
                      statusBg = const Color(0xFFFEF2F2);
                      statusIcon = Icons.warning_amber_rounded;
                    } else if (isExcessOnlyPartial) {
                      statusLabel = 'خصم زيادة مقدمة';
                      statusColor = const Color(0xFF334155);
                      statusBg = const Color(0xFFF1F5F9);
                      statusIcon = Icons.savings_outlined;
                    } else if (isPartiallyPaid) {
                      statusLabel = 'مدفوع جزئياً';
                      statusColor = const Color(0xFFD97706);
                      statusBg = const Color(0xFFFFFBEB);
                      statusIcon = Icons.hourglass_bottom_rounded;
                    } else {
                      statusLabel = 'مستحق';
                      statusColor = const Color(0xFF334155);
                      statusBg = const Color(0xFFF1F5F9);
                      statusIcon = Icons.schedule_rounded;
                    }

                    // Actual payment date cell
                    Widget paidDateWidget;
                    if (alloc.paidAt == null) {
                      paidDateWidget = Text(
                        '—',
                        style: TextStyle(color: Colors.grey.shade400),
                      );
                    } else if (isExcessOnlyPartial ||
                        alloc.isPaidOnlyFromExcess) {
                      final paidDateStr = DateFormat(
                        'yyyy/MM/dd',
                      ).format(alloc.paidAt!);
                      paidDateWidget = Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'سُدِّدت مسبقاً في $paidDateStr',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                              fontSize: 11.5,
                              color: Colors.purple.shade700,
                            ),
                          ),
                          Text(
                            'خصم زيادة مقدمة',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.purple.shade700,
                            ),
                          ),
                        ],
                      );
                    } else {
                      final paidDateStr = DateFormat(
                        'yyyy/MM/dd',
                      ).format(alloc.paidAt!);
                      final diffDays = alloc.daysFromDueDate ?? 0;
                      String timingText;
                      Color timingColor;
                      if (diffDays < 0) {
                        timingText = 'قبل الموعد (${diffDays.abs()} ي)';
                        timingColor = Colors.teal.shade700;
                      } else if (diffDays == 0) {
                        timingText = 'في الموعد';
                        timingColor = AppColors.success;
                      } else {
                        timingText = 'بعد الموعد ($diffDays ي)';
                        timingColor = AppColors.error;
                      }
                      paidDateWidget = Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            paidDateStr,
                            style: const TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            timingText,
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: timingColor,
                            ),
                          ),
                        ],
                      );
                    }

                    return DataRow(
                      color: WidgetStateProperty.resolveWith<Color?>((states) {
                        if (index.isOdd) return const Color(0xFFFAFAFC);
                        return Colors.white;
                      }),
                      cells: [
                        DataCell(
                          Container(
                            width: 28,
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: isPaid
                                  ? AppColors.successContainer
                                  : const Color(0xFFF3F4F6),
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              '${entry.installmentNumber}',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                                color: isPaid
                                    ? AppColors.success
                                    : Colors.grey.shade800,
                              ),
                            ),
                          ),
                        ),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.event_outlined,
                                size: 15,
                                color: Colors.grey,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                DateFormat('yyyy/MM/dd').format(entry.dueDate),
                              ),
                            ],
                          ),
                        ),
                        DataCell(
                          Text(
                            '${Money(entry.amountPiasters).toDisplay()} ج.م',
                            style: const TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        DataCell(
                          () {
                            final mergeInfo =
                                mergedRemainderByInstallment[
                                    entry.installmentNumber];
                            if (alloc.totalPaidPiasters <= 0 &&
                                mergeInfo == null) {
                              return Text(
                                '0.00 ج.م',
                                style: TextStyle(
                                  color: Colors.grey.shade500,
                                  fontSize: 12,
                                ),
                              );
                            }
                            final excessWidgets = <Widget>[];
                            if (alloc.hasExcessCarryOver) {
                              excessWidgets.add(
                                Text(
                                  'مخصوم ${Money(alloc.paidFromExcessPiasters).toDisplay()} ج.م من زيادة مدفوعة مسبقاً',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 10,
                                    color: Colors.purple.shade700,
                                  ),
                                ),
                              );
                            }
                            if (alloc.paidRegularPiasters > 0 &&
                                alloc.paidAt != null) {
                              final paymentsOnDate = paymentsList.where(
                                (p) =>
                                    p.deletedAt == null &&
                                    p.receiptNumber != 'DOWN_PAYMENT' &&
                                    p.receiptNumber != 'INTEREST_WAIVER' &&
                                    p.paymentMethod != 'waiver' &&
                                    p.paidAt.year == alloc.paidAt!.year &&
                                    p.paidAt.month == alloc.paidAt!.month &&
                                    p.paidAt.day == alloc.paidAt!.day,
                              );
                              final actualPaidOnDate = paymentsOnDate.fold<int>(
                                0,
                                (s, p) => s + p.amountPiasters,
                              );
                              final excessPiasters =
                                  actualPaidOnDate - alloc.paidRegularPiasters;
                              if (excessPiasters > 0) {
                                final hasExcessToNext = paymentsOnDate.any(
                                  (p) => (p.notes ?? '').contains(
                                    '[EXCESS_TO_NEXT]',
                                  ),
                                );
                                final destText = hasExcessToNext
                                    ? 'للقسط التالي'
                                    : 'لآخر قسط';
                                excessWidgets.add(
                                  Text(
                                    'تم دفع ${Money(actualPaidOnDate).toDisplay()} ج.م — ترحيل ${Money(excessPiasters).toDisplay()} ج.م $destText',
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontSize: 10,
                                      color: Colors.teal.shade700,
                                    ),
                                  ),
                                );
                              }
                            }
                            if (mergeInfo != null) {
                              final destText = mergeInfo.toNext
                                  ? 'للقسط التالي'
                                  : 'لآخر قسط';
                              excessWidgets.add(
                                Text(
                                  mergeInfo.piasters > 0
                                      ? 'تم ترحيل فكة ${Money(mergeInfo.piasters).toDisplay()} ج.م $destText'
                                      : 'تم ترحيل الفكة المتبقية $destText',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 10,
                                    color: Colors.orange.shade800,
                                  ),
                                ),
                              );
                            }
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${Money(alloc.totalPaidPiasters).toDisplay()} ج.م',
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                      color: alloc.hasExcessCarryOver
                                          ? Colors.purple.shade700
                                          : AppColors.success,
                                    ),
                                  ),
                                  ...excessWidgets,
                                ],
                              ),
                            );
                          }(),
                        ),
                        DataCell(
                          Text(
                            '${Money(isContractCompleted ? 0 : alloc.remainingPiasters).toDisplay()} ج.م',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                              color:
                                  (isContractCompleted ||
                                      alloc.remainingPiasters == 0)
                                  ? AppColors.success
                                  : AppColors.onSurface,
                            ),
                          ),
                        ),
                        DataCell(paidDateWidget),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: statusBg,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: statusColor.withValues(alpha: 0.3),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      statusIcon,
                                      size: 14,
                                      color: statusColor,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      statusLabel,
                                      style: TextStyle(
                                        fontFamily: 'Cairo',
                                        color: statusColor,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (entry.isDeferred) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message:
                                      entry.deferralReason ??
                                      'تم ترحيل هذا القسط',
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.shade50,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: Colors.amber.shade400,
                                      ),
                                    ),
                                    child: Text(
                                      'مرحّل',
                                      style: TextStyle(
                                        fontFamily: 'Cairo',
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.amber.shade900,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        DataCell(
                          (!isPaid &&
                                  !isContractCompleted &&
                                  contract.status != 'cancelled')
                              ? TextButton.icon(
                                  onPressed: () => _openDeferInstallmentDialog(
                                    context,
                                    context.read<InstallmentDetailCubit>(),
                                    alloc,
                                  ),
                                  icon: Icon(
                                    Icons.update_rounded,
                                    size: 16,
                                    color: Colors.amber.shade800,
                                  ),
                                  label: Text(
                                    'ترحيل قسط',
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.amber.shade900,
                                    ),
                                  ),
                                )
                              : const Text('—'),
                        ),
                      ],
                    );
                  }).toList(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPaymentsLogSection(
    BuildContext context,
    List<InstallmentPaymentEntity> payments,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.receipt_long_rounded,
                      color: AppColors.success,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'سجل الدفعات والمتحصلات',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${payments.length} دفعات مسجلة',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (payments.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  'لم يتم تسجيل أي دفعات حتى الآن',
                  style: TextStyle(fontFamily: 'Cairo', color: Colors.grey),
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: payments.length,
              separatorBuilder: (_, index) =>
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
              itemBuilder: (context, index) {
                final payment = payments[index];
                final dateStr = DateFormat(
                  'yyyy/MM/dd • HH:mm',
                ).format(payment.paidAt);
                final isDownPayment = payment.receiptNumber == 'DOWN_PAYMENT';
                final isWaiver =
                    payment.receiptNumber == 'INTEREST_WAIVER' ||
                    payment.paymentMethod == 'waiver';
                final isEarlySettlement =
                    payment.receiptNumber == 'EARLY_SETTLEMENT';
                final hasEarlySettlement = payments.any(
                  (p) => p.receiptNumber == 'EARLY_SETTLEMENT',
                );
                final payMethodAr = isWaiver
                    ? (hasEarlySettlement
                          ? 'إعفاء زيادة تقسيط (لا يدخل الدرج)'
                          : 'خصم سماح / جبر (لا يدخل الدرج)')
                    : payment.paymentMethod == 'cash'
                    ? 'نقدي'
                    : payment.paymentMethod == 'card'
                    ? 'بطاقة / فيزا'
                    : payment.paymentMethod;

                final Color iconBg = isWaiver
                    ? AppColors.secondary.withValues(alpha: 0.12)
                    : isEarlySettlement
                    ? Colors.teal.shade50
                    : isDownPayment
                    ? const Color(0xFFE0F2FE)
                    : const Color(0xFFDCFCE7);
                final Color iconColor = isWaiver
                    ? AppColors.secondary
                    : isEarlySettlement
                    ? Colors.teal.shade700
                    : isDownPayment
                    ? const Color(0xFF0369A1)
                    : AppColors.success;
                final IconData iconData = isWaiver
                    ? Icons.local_offer_rounded
                    : isEarlySettlement
                    ? Icons.bolt_rounded
                    : isDownPayment
                    ? Icons.account_balance_wallet_rounded
                    : Icons.check_circle_rounded;
                final String titleText = isWaiver
                    ? (hasEarlySettlement
                          ? 'إعفاء سداد مبكر'
                          : 'خصم سماح / جبر: ${Money(payment.amountPiasters).toDisplay()} ج.م')
                    : isEarlySettlement
                    ? 'سداد مبكر / تسوية نهائية: ${Money(payment.amountPiasters).toDisplay()} ج.م'
                    : isDownPayment
                    ? 'دفعة مقدمة'
                    : 'دفعة قسط: ${Money(payment.amountPiasters).toDisplay()} ج.م';

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: iconBg,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(iconData, color: iconColor, size: 22),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              titleText,
                              style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: AppColors.onSurface,
                              ),
                            ),
                            if (payment.notes != null &&
                                payment.notes!.trim().isNotEmpty) ...[
                              const SizedBox(height: 1),
                              Text(
                                () {
                                  var cleaned = payment.notes!.trim();
                                  final tags = <String>[];
                                  if (cleaned.contains('[EXCESS_TO_NEXT]')) {
                                    tags.add('خصم الزيادة على القسط التالي');
                                    cleaned = cleaned
                                        .replaceAll('[EXCESS_TO_NEXT]', '')
                                        .trim();
                                  }
                                  if (cleaned.contains('[WAIVER_FROM_LAST]')) {
                                    tags.add('خصم من آخر قسط للخلف');
                                    cleaned = cleaned
                                        .replaceAll('[WAIVER_FROM_LAST]', '')
                                        .trim();
                                  }
                                  if (tags.isEmpty) return cleaned;
                                  final prefix = tags.join(' • ');
                                  return cleaned.isEmpty
                                      ? prefix
                                      : '$prefix • $cleaned';
                                }(),
                                style: TextStyle(
                                  fontFamily: 'Cairo',
                                  fontSize: 11,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ],
                            const SizedBox(height: 2),
                            Wrap(
                              spacing: 8,
                              children: [
                                Text(
                                  'الطريقة: $payMethodAr',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 11,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                Text(
                                  '•',
                                  style: TextStyle(color: Colors.grey.shade400),
                                ),
                                Text(
                                  'بواسطة: ${payment.recordedBy}',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 11,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                Text(
                                  '•',
                                  style: TextStyle(color: Colors.grey.shade400),
                                ),
                                Text(
                                  dateStr,
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 11,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: iconBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: iconColor.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          isWaiver
                              ? '-${Money(payment.amountPiasters).toDisplay()} ج.م (إعفاء)'
                              : '${Money(payment.amountPiasters).toDisplay()} ج.م',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: iconColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildBadge(String status) {
    Color color;
    Color bg;
    String label;
    IconData icon;

    switch (status) {
      case 'active':
        color = const Color(0xFF334155);
        bg = const Color(0xFFF1F5F9);
        label = 'عقد نشط';
        icon = Icons.verified_rounded;
        break;
      case 'overdue':
        color = AppColors.error;
        bg = const Color(0xFFFEF2F2);
        label = 'متأخر في السداد';
        icon = Icons.error_rounded;
        break;
      case 'legal_case':
        color = const Color(0xFFC2410C);
        bg = const Color(0xFFFFFBEB);
        label = 'إجراء قانوني (قضايا)';
        icon = Icons.gavel_rounded;
        break;
      case 'completed':
        color = AppColors.success;
        bg = const Color(0xFFECFDF5);
        label = 'عقد مكتمل';
        icon = Icons.task_alt_rounded;
        break;
      case 'written_off':
      case 'cancelled_bad_debt':
        color = AppColors.error;
        bg = const Color(0xFFFEF2F2);
        label = 'دين معدوم (تهرب)';
        icon = Icons.cancel_rounded;
        break;
      case 'cancelled':
        color = Colors.grey.shade700;
        bg = const Color(0xFFF1F5F9);
        label = 'عقد ملغي';
        icon = Icons.block_rounded;
        break;
      default:
        color = Colors.grey.shade700;
        bg = const Color(0xFFF1F5F9);
        label = status;
        icon = Icons.info_outline_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontFamily: 'Cairo',
              color: color,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPromissoryNoteBanner(
    BuildContext context,
    InstallmentDetailCubit cubit,
    CustomerInstallmentEntity contract,
  ) {
    if (!contract.hasPromissoryNote) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.outlineVariant),
        ),
        child: const Row(
          children: [
            Icon(
              Icons.do_not_disturb_on_outlined,
              color: AppColors.onSurfaceVariant,
              size: 18,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'لا يوجد إيصال / وصل أمانة مسجل لهذا العقد',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (contract.promissoryNoteDelivered) {
      final deliveredDate = contract.promissoryNoteDeliveredAt != null
          ? DateFormat('yyyy/MM/dd').format(contract.promissoryNoteDeliveredAt!)
          : null;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.outlineVariant),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.verified_rounded,
              color: AppColors.success,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                deliveredDate != null
                    ? 'تم تسليم وصل الأمانة للعميل بتاريخ $deliveredDate'
                    : 'تم تسليم وصل الأمانة للعميل',
                style: const TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: AppColors.onSurface,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.inventory_2_outlined,
            color: AppColors.onSurfaceVariant,
            size: 18,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'وصل الأمانة في الخزينة (لم يُسلَّم للعميل بعد)',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.onSurface,
              ),
            ),
          ),
          InkWell(
            onTap: () => _confirmDeliverPromissoryNote(context, cubit),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.outlineVariant),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_rounded,
                    color: AppColors.onSurface,
                    size: 14,
                  ),
                  SizedBox(width: 4),
                  Text(
                    'تسليم الوصل للعميل',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: AppColors.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeliverPromissoryNote(
    BuildContext context,
    InstallmentDetailCubit cubit,
  ) async {
    final result = await showPromissoryNoteDeliveryDialog(
      context,
      customerName: cubit.state.customerName,
    );

    if (result != null && context.mounted) {
      final success = await cubit.markPromissoryNoteDelivered(
        result != PromissoryNoteDeliveryResult.inSafe,
        hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
      );
      if (success && context.mounted) {
        final message = result == PromissoryNoteDeliveryResult.noReceipt
            ? 'تم توثيق: لا يوجد إيصال أمانة لهذا العميل'
            : result == PromissoryNoteDeliveryResult.delivered
            ? 'تم توثيق تسليم وصل الأمانة للعميل بنجاح'
            : 'تم الإبقاء على وصل الأمانة في الخزينة';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: result == PromissoryNoteDeliveryResult.inSafe
                ? Colors.blueGrey
                : Colors.green,
          ),
        );
      }
    }
  }

  Future<void> _confirmToggleLegalCase(
    BuildContext context,
    InstallmentDetailCubit cubit,
    bool isLegalCase,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(
              isLegalCase ? Icons.gavel_rounded : Icons.undo_rounded,
              color: isLegalCase ? Colors.amber.shade800 : AppColors.primary,
            ),
            const SizedBox(width: 8),
            Text(
              isLegalCase
                  ? 'تحويل العقد لإجراء قانوني'
                  : 'إلغاء الإجراء القانوني',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
          ],
        ),
        content: Text(
          isLegalCase
              ? 'هل أنت متأكد من تحويل هذا العقد إلى "إجراء قانوني"؟\nسيتم نقله من قائمة المتأخرات العادية إلى قسم الإجراءات القانونية.'
              : 'هل تريد إعادة العقد إلى الحالة النشطة الطبيعية؟',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('تراجع'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: isLegalCase
                  ? Colors.amber.shade800
                  : AppColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(isLegalCase ? 'تأكيد التحويل' : 'تأكيد الإعادة'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final success = await cubit.updateLegalStatus(isLegalCase);
      if (!context.mounted) return;
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isLegalCase
                  ? 'تم تحويل العقد للإجراءات القانونية بنجاح'
                  : 'تمت إعادة العقد للحالة النشطة بنجاح',
            ),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              cubit.state.errorMessage ??
                  'تعذر تغيير حالة العقد، يرجى المحاولة ثانية',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _openJudicialSettlementDialog(
    BuildContext context,
    InstallmentDetailCubit cubit,
    InstallmentDetailState state,
    CustomerInstallmentEntity contract,
  ) async {
    final featureGate = getIt<FeatureGate>();
    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await featureGate.getMeta('installments.pin.require')) != '0';

    final remainingPounds = (contract.remainingPiasters / 100).toStringAsFixed(
      2,
    );
    final amountCtrl = TextEditingController(text: remainingPounds);
    final notesCtrl = TextEditingController(
      text: 'تحصيل وتسوية قضائية (تم التخليص بالقسم/المحكمة)',
    );
    final pinCtrl = TextEditingController();
    String paymentMethod = 'cash';

    if (!context.mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.gavel_rounded,
                  color: AppColors.success,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'تحصيل وتسوية قضائية (تم التخليص)',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.outlineVariant),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'العميل: ${state.customerName ?? "—"}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'إجمالي المتبقي بالقضية: ${Money(contract.remainingPiasters).toDisplay()} ج.م',
                          style: const TextStyle(
                            color: AppColors.error,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'المبلغ المحصل فعلياً (ج.م) *',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.payments_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'طريقة التحصيل:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      ChoiceChip(
                        label: const Text('نقدي (خزينة المحل)'),
                        selected: paymentMethod == 'cash',
                        onSelected: (val) {
                          if (val) setDialogState(() => paymentMethod = 'cash');
                        },
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: const Text('بطاقة / تحويل بنكي'),
                        selected: paymentMethod == 'card',
                        onSelected: (val) {
                          if (val) setDialogState(() => paymentMethod = 'card');
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظات محضر الصلح / القضية',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.notes_rounded),
                    ),
                  ),
                  if (isPinRequired) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: pinCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'الرقم السري للمدير *',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.lock_rounded),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.success,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              icon: const Icon(Icons.check_circle_rounded, size: 18),
              label: const Text(
                'إثبات التحصيل والتسوية',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              onPressed: () {
                final text = amountCtrl.text.trim();
                final val = double.tryParse(text);
                if (val == null || val < 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('يرجى إدخال مبلغ صحيح')),
                  );
                  return;
                }
                Navigator.of(dialogCtx).pop(true);
              },
            ),
          ],
        ),
      ),
    );

    if (confirmed == true && context.mounted) {
      final collectedPounds = double.tryParse(amountCtrl.text.trim()) ?? 0;
      final collectedPiasters = (collectedPounds * 100).round();
      final waivedPiasters = (contract.remainingPiasters - collectedPiasters)
          .clamp(0, contract.remainingPiasters);

      final ok = await cubit.settleEarly(
        waivedInterestPiasters: waivedPiasters,
        paymentMethod: paymentMethod,
        pin: pinCtrl.text.trim(),
        notes: notesCtrl.text.trim(),
        settledAt: DateTime.now(),
      );

      if (ok && context.mounted) {
        final result = await showPromissoryNoteDeliveryDialog(
          context,
          customerName: state.customerName,
        );
        if (result != null && context.mounted) {
          await cubit.markPromissoryNoteDelivered(
            result != PromissoryNoteDeliveryResult.inSafe,
            hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
          );
        }

        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.success,
            content: Text(
              'تم إثبات التحصيل والتسوية القضائية وإقفال العقد بنجاح — محصل: ${Money(collectedPiasters).toDisplay()} ج.م',
            ),
          ),
        );
      } else if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.error,
            content: Text(
              cubit.state.errorMessage ?? 'تعذر إتمام التسوية القضائية',
            ),
          ),
        );
      }
    }
  }

  Future<void> _confirmBadDebtWriteOff(
    BuildContext context,
    InstallmentDetailCubit cubit,
    CustomerInstallmentEntity contract,
  ) async {
    final featureGate = getIt<FeatureGate>();
    final isAdmin = await featureGate.isCurrentUserAdmin();
    if (!context.mounted) return;

    if (!isAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('غير مصرح: إعدام الديون متاح للمدير فقط'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    final isPinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : (await featureGate.getMeta('installments.pin.require')) != '0';

    final reasonCtrl = TextEditingController(
      text: 'تهرب من السداد / تعذر التحصيل القضائي',
    );
    final pinCtrl = TextEditingController();

    if (!context.mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.block_rounded,
                color: AppColors.error,
                size: 22,
              ),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'إثبات تهرب / إعدام دين العقد',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: AppColors.error.withValues(alpha: 0.3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'تحذير هام:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppColors.error,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '• سيتم إعدام الرصيد المتبقي (${Money(contract.remainingPiasters).toDisplay()} ج.م) كخسارة.\n'
                      '• سيتم إدراج العميل تلقائياً في "القائمة المحظورة" في النظام.\n'
                      '• تُقفل حالة العقد نهائياً كـ "دين معدوم (تهرب)".',
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: Color(0xFF7F1D1D),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(
                  labelText: 'سبب إعدام الدين *',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.report_problem_outlined),
                ),
              ),
              if (isPinRequired) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'الرقم السري للمدير *',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.lock_rounded),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('تراجع'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text(
              'تأكيد إعدام الدين والحظر',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final success = await cubit.writeOffBadDebt(
        reason: reasonCtrl.text.trim(),
        pin: pinCtrl.text.trim(),
      );
      if (!context.mounted) return;
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تم إثبات التهرب وإعدام الدين وإدراج العميل في القائمة المحظورة',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              cubit.state.errorMessage ?? 'تعذر إتمام عملية إعدام الدين',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }
}
