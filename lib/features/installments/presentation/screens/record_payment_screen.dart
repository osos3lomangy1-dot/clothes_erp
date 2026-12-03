import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../customers/domain/repositories/customer_repository.dart';
import '../../../invoices/data/services/receipt_settings_service.dart';
import '../../data/services/installment_automation_settings_service.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/facades/installments_facade.dart';
import '../../domain/services/installment_whatsapp_helper.dart';
import '../cubits/record_payment_cubit.dart';
import '../widgets/promissory_note_delivery_dialog.dart';

/// Opens a polished modal dialog to record an installment payment while
/// keeping the customer's schedule visible in the background.
Future<bool?> showRecordPaymentDialog(
  BuildContext context, {
  required String contractId,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BlocProvider(
      create: (_) => RecordPaymentCubit(
        contractId: contractId,
        facade: getIt<InstallmentsFacade>(),
        featureGate: getIt<FeatureGate>(),
      ),
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        backgroundColor: AppColors.surface,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 740),
          child: const _RecordPaymentView(isDialog: true),
        ),
      ),
    ),
  );
}

class RecordPaymentScreen extends StatelessWidget {
  final String contractId;

  const RecordPaymentScreen({super.key, required this.contractId});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => RecordPaymentCubit(
        contractId: contractId,
        facade: getIt<InstallmentsFacade>(),
        featureGate: getIt<FeatureGate>(),
      ),
      child: const _RecordPaymentView(isDialog: false),
    );
  }
}

class _RecordPaymentView extends StatefulWidget {
  final bool isDialog;

  const _RecordPaymentView({this.isDialog = false});

  @override
  State<_RecordPaymentView> createState() => _RecordPaymentViewState();
}

class _RecordPaymentViewState extends State<_RecordPaymentView> {
  final _amountController = TextEditingController();
  final _notesController = TextEditingController();
  final _pinController = TextEditingController();
  final _receiptController = TextEditingController();
  String _paymentMethod = 'cash';
  DateTime _paymentDate = DateTime.now();
  InstallmentAutomationSettings _autoSettings =
      InstallmentAutomationSettingsService.currentOrDefault;
  bool _excessToNext = false;
  bool _showExcessOverride = false;
  bool? _underpaymentMergeOverride;
  bool _showUnderpaymentOverride = false;

  @override
  void initState() {
    super.initState();
    _excessToNext =
        _autoSettings.excessBehavior == InstallmentExcessBehavior.next;
    _guardFeature();
    _loadAutomationSettings();
    _amountController.addListener(() => setState(() {}));
  }

  Future<void> _loadAutomationSettings() async {
    if (!getIt.isRegistered<InstallmentAutomationSettingsService>()) return;
    final loaded =
        await getIt<InstallmentAutomationSettingsService>().load();
    if (!mounted) return;
    setState(() {
      _autoSettings = loaded;
      if (!_showExcessOverride) {
        _excessToNext =
            loaded.excessBehavior == InstallmentExcessBehavior.next;
      }
    });
  }

  bool _effectiveShouldMergeRemainder(
    int enteredPiasters,
    int currentDueAmountPiasters,
  ) {
    if (_underpaymentMergeOverride != null) {
      return _underpaymentMergeOverride!;
    }
    final remainder = currentDueAmountPiasters - enteredPiasters;
    if (remainder <= 0) return false;
    switch (_autoSettings.underpaymentBehavior) {
      case InstallmentUnderpaymentBehavior.keepOpen:
        return false;
      case InstallmentUnderpaymentBehavior.mergeSmallRemainder:
        return remainder <= _autoSettings.smallRemainderThresholdPiasters;
      case InstallmentUnderpaymentBehavior.alwaysMergeToLast:
        return true;
    }
  }

  Future<void> _pickPaymentDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _paymentDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null && mounted) {
      setState(() {
        _paymentDate = DateTime(
          picked.year,
          picked.month,
          picked.day,
          now.hour,
          now.minute,
          now.second,
        );
      });
    }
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
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    _pinController.dispose();
    _receiptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<RecordPaymentCubit>();

    final bodyContent = BlocConsumer<RecordPaymentCubit, RecordPaymentState>(
      listener: (context, state) {
        if (state.errorMessage != null && state.errorMessage!.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(state.errorMessage!),
              backgroundColor: Colors.red,
            ),
          );
        }
      },
      builder: (context, state) {
        if (state.status == RecordPaymentStatus.loading) {
          return const Center(child: CircularProgressIndicator());
        }

        if (state.status == RecordPaymentStatus.error) {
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
                Text('خطأ: ${state.errorMessage ?? "تعذر تحميل بيانات العقد"}'),
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () => cubit.load(),
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          );
        }

        final remainingDisplay = Money(state.remainingPiasters).toDisplay();
        final currentDueAmountPiasters =
            state.nextInstallmentRemainingPiasters > 0
            ? state.nextInstallmentRemainingPiasters
            : state.monthlyAmountPiasters;
        final monthlyDisplay = Money(currentDueAmountPiasters).toDisplay();
        final enteredDouble =
            double.tryParse(_amountController.text.trim()) ?? 0;
        final enteredPiasters = (enteredDouble * 100).round();
        final excessPiasters =
            (enteredPiasters > currentDueAmountPiasters &&
                enteredPiasters <= state.remainingPiasters)
            ? (enteredPiasters - currentDueAmountPiasters)
            : 0;

        final paidDay = DateTime(
          _paymentDate.year,
          _paymentDate.month,
          _paymentDate.day,
        );
        String? timingBadgeText;
        Color timingBadgeColor = AppColors.success;
        if (state.nextDueDate != null) {
          final dueDay = DateTime(
            state.nextDueDate!.year,
            state.nextDueDate!.month,
            state.nextDueDate!.day,
          );
          final diff = paidDay.difference(dueDay).inDays;
          if (diff < 0) {
            timingBadgeText = 'قبل الموعد بـ ${diff.abs()} يوم';
            timingBadgeColor = Colors.teal.shade700;
          } else if (diff == 0) {
            timingBadgeText = 'في موعد الاستحقاق';
            timingBadgeColor = AppColors.success;
          } else {
            timingBadgeText = 'بعد الموعد بـ $diff يوم';
            timingBadgeColor = AppColors.error;
          }
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Summary Card
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'الرصيد المتبقي على العقد',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$remainingDisplay ج.م',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                color: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              state.nextInstallmentNumber != null
                                  ? 'المستحق للقسط #${state.nextInstallmentNumber}'
                                  : 'قيمة القسط',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$monthlyDisplay ج.م',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (state.nextDueDate != null) ...[
                      const Divider(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.event_note_rounded,
                                size: 16,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'تاريخ استحقاق القسط القادم:',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            DateFormat('yyyy/MM/dd').format(state.nextDueDate!),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // Amount Input
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'تفاصيل الدفعة',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Payment Date Row (recorded whether early or late)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8F9FC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.calendar_today_rounded,
                            size: 18,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'تاريخ السداد الفعلي (يُسجَّل تلقائياً)',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Text(
                                      DateFormat(
                                        'yyyy/MM/dd',
                                      ).format(_paymentDate),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                    if (timingBadgeText != null) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: timingBadgeColor.withValues(
                                            alpha: 0.12,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Text(
                                          timingBadgeText,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: timingBadgeColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _pickPaymentDate,
                            icon: const Icon(
                              Icons.edit_calendar_rounded,
                              size: 16,
                            ),
                            label: const Text('تغيير'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    TextField(
                      controller: _amountController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'المبلغ المدفوع (ج.م) *',
                        hintText: monthlyDisplay,
                        border: const OutlineInputBorder(),
                        suffixText: 'ج.م',
                      ),
                    ),
                    if (excessPiasters > 0) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.purple.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.purple.shade200),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.fast_rewind_rounded,
                                  color: AppColors.primary,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _excessToNext
                                        ? 'تلقائياً حسب إعدادات المحل: سداد القسط الحالي (${Money(currentDueAmountPiasters).toDisplay()} ج.م) وخصم الزيادة (${Money(excessPiasters).toDisplay()} ج.م) من القسط التالي.'
                                        : 'تلقائياً حسب إعدادات المحل: سداد القسط الحالي (${Money(currentDueAmountPiasters).toDisplay()} ج.م) وترحيل الزيادة (${Money(excessPiasters).toDisplay()} ج.م) لآخر قسط.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton(
                                key: const Key('toggle_excess_override_btn'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () => setState(
                                  () => _showExcessOverride = !_showExcessOverride,
                                ),
                                child: Text(
                                  _showExcessOverride
                                      ? 'إخفاء التعديل اليدوي'
                                      : 'تغيير الوجهة لهذه الدفعة',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                            if (_showExcessOverride) ...[
                              const SizedBox(height: 4),
                              SizedBox(
                                width: double.infinity,
                                child: SegmentedButton<bool>(
                                  key: const Key('excess_destination_selector'),
                                  segments: const [
                                    ButtonSegment<bool>(
                                      value: false,
                                      label: Text(
                                        'ترحيل لآخر قسط',
                                        style: TextStyle(fontSize: 11.5),
                                      ),
                                    ),
                                    ButtonSegment<bool>(
                                      value: true,
                                      label: Text(
                                        'خصم من القسط التالي',
                                        style: TextStyle(fontSize: 11.5),
                                      ),
                                    ),
                                  ],
                                  selected: {_excessToNext},
                                  onSelectionChanged: (sel) {
                                    if (sel.isNotEmpty) {
                                      setState(() => _excessToNext = sel.first);
                                    }
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        TextButton(
                          onPressed: () =>
                              _amountController.text = monthlyDisplay,
                          child: const Text('دفع القسط الحالي'),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () =>
                              _amountController.text = remainingDisplay,
                          child: const Text('سداد كامل المبلغ'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Payment Method
                    const Text(
                      'طريقة الدفع',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('نقدي (كاش)')),
                            selected: _paymentMethod == 'cash',
                            onSelected: (val) {
                              if (val) setState(() => _paymentMethod = 'cash');
                            },
                            selectedColor: AppColors.primary.withValues(
                              alpha: 0.15,
                            ),
                            checkmarkColor: AppColors.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('بطاقة / بنكي')),
                            selected: _paymentMethod == 'card',
                            onSelected: (val) {
                              if (val) setState(() => _paymentMethod = 'card');
                            },
                            selectedColor: AppColors.primary.withValues(
                              alpha: 0.15,
                            ),
                            checkmarkColor: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Receipt Number (optional)
                    TextField(
                      controller: _receiptController,
                      decoration: const InputDecoration(
                        labelText: 'رقم الإيصال / السند (اختياري)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Notes (optional)
                    TextField(
                      controller: _notesController,
                      decoration: const InputDecoration(
                        labelText: 'ملاحظات إضافية (اختياري)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Optional: close partial installment and merge remainder into last
                    if (enteredPiasters > 0 &&
                        enteredPiasters < currentDueAmountPiasters &&
                        state.remainingPiasters > currentDueAmountPiasters &&
                        state.nextInstallmentNumber != null) ...[
                      Builder(
                        builder: (context) {
                          final willMerge = _effectiveShouldMergeRemainder(
                            enteredPiasters,
                            currentDueAmountPiasters,
                          );
                          final rem = currentDueAmountPiasters - enteredPiasters;
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.outlineVariant,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.info_outline_rounded,
                                      size: 18,
                                      color: AppColors.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        willMerge
                                            ? (_autoSettings.underpaymentDestination ==
                                                    InstallmentUnderpaymentDestination
                                                        .next
                                                ? 'تلقائياً حسب إعدادات المحل: سيتم إقفال القسط وترحيل المتبقي (${Money(rem).toDisplay()} ج.م) للقسط التالي.'
                                                : 'تلقائياً حسب إعدادات المحل: سيتم إقفال القسط وترحيل المتبقي (${Money(rem).toDisplay()} ج.م) لآخر قسط.')
                                            : 'تلقائياً حسب إعدادات المحل: سيبقى القسط مفتوحاً بمتبقي (${Money(rem).toDisplay()} ج.م).',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.onSurface,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      key: const Key(
                                        'toggle_underpayment_override_btn',
                                      ),
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _showUnderpaymentOverride = true;
                                          _underpaymentMergeOverride = !willMerge;
                                        });
                                      },
                                      child: const Text(
                                        'تعديل استثنائي',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                                if (_showUnderpaymentOverride)
                                  CheckboxListTile(
                                    key: const Key(
                                      'record_payment_merge_remainder_cb',
                                    ),
                                    value: willMerge,
                                    activeColor: AppColors.primary,
                                    contentPadding: EdgeInsets.zero,
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    title: const Text(
                                      'إقفال القسط الحالي وترحيل المتبقي على آخر قسط',
                                      style: TextStyle(fontSize: 12.5),
                                    ),
                                    onChanged: (v) {
                                      setState(
                                        () => _underpaymentMergeOverride =
                                            v ?? false,
                                      );
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                    ],

                    // Manager PIN (hidden completely when disabled in settings)
                    if (state.isPinRequired) ...[
                      TextField(
                        controller: _pinController,
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'الرقم السري للمدير (PIN) *',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.lock_outline_rounded),
                        ),
                      ),
                      const SizedBox(height: 24),
                    ] else
                      const SizedBox(height: 8),

                    // Submit Button
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: state.isSubmitting
                            ? null
                            : () => _handleSubmit(context, cubit, state),
                        child: state.isSubmitting
                            ? const CircularProgressIndicator(
                                color: Colors.white,
                              )
                            : const Text(
                                'تأكيد تسجيل الدفعة',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );

    if (widget.isDialog) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.payment_rounded,
                    color: AppColors.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'تسجيل دفعة قسط',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 17,
                      color: AppColors.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  tooltip: 'إغلاق',
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ],
            ),
          ),
          Flexible(child: bodyContent),
        ],
      );
    }

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.onSurface,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_rounded,
            color: AppColors.onSurface,
          ),
          tooltip: 'رجوع',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text(
          'تسجيل دفعة قسط',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 18,
            color: AppColors.onSurface,
          ),
        ),
      ),
      body: bodyContent,
    );
  }

  void _handleSubmit(
    BuildContext context,
    RecordPaymentCubit cubit,
    RecordPaymentState state,
  ) async {
    if (state.isSubmitting) return;
    final amountText = _amountController.text.trim();
    if (amountText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الرجاء إدخال المبلغ المدفوع')),
      );
      return;
    }

    final amountEgp = double.tryParse(amountText);
    if (amountEgp == null || amountEgp <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الرجاء إدخال مبلغ صحيح أكبر من صفر')),
      );
      return;
    }

    final amountPiasters = (amountEgp * 100).round();
    if (amountPiasters > state.remainingPiasters) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('المبلغ المدخل يتجاوز الرصيد المتبقي على العقد'),
        ),
      );
      return;
    }

    final pin = _pinController.text.trim();
    if (state.isPinRequired && pin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الرقم السري للمدير مطلوب لإتمام الدفعة')),
      );
      return;
    }

    final currentDueAmountPiasters =
        state.nextInstallmentRemainingPiasters > 0
        ? state.nextInstallmentRemainingPiasters
        : state.monthlyAmountPiasters;
    final shouldMergeRemainder =
        amountPiasters > 0 &&
        amountPiasters < currentDueAmountPiasters &&
        state.remainingPiasters > currentDueAmountPiasters &&
        state.nextInstallmentNumber != null &&
        _effectiveShouldMergeRemainder(
          amountPiasters,
          currentDueAmountPiasters,
        );

    final rawNotes = _notesController.text.trim();
    final hasExcess =
        amountPiasters > currentDueAmountPiasters &&
        amountPiasters <= state.remainingPiasters;
    final String? effectiveNotes;
    if (hasExcess && _excessToNext) {
      effectiveNotes = rawNotes.isEmpty
          ? '[EXCESS_TO_NEXT]'
          : '$rawNotes [EXCESS_TO_NEXT]';
    } else {
      effectiveNotes = rawNotes.isEmpty ? null : rawNotes;
    }

    final isFullSettlement = (amountPiasters >= state.remainingPiasters);
    final success = await cubit.submit(
      amountPiasters: amountPiasters,
      paymentMethod: _paymentMethod,
      notes: effectiveNotes,
      pin: pin,
      receiptNumber: _receiptController.text.trim().isEmpty
          ? null
          : _receiptController.text.trim(),
      paidAt: _paymentDate,
    );

    if (success && context.mounted) {
      if (shouldMergeRemainder) {
        final mergeMode = _autoSettings.underpaymentDestination ==
                InstallmentUnderpaymentDestination.next
            ? InstallmentDeferralMode.mergeRemainderIntoNext
            : InstallmentDeferralMode.mergeRemainderIntoLast;
        final deferRes = await getIt<InstallmentsFacade>().deferInstallment(
          contractId: cubit.contractId,
          installmentNumber: state.nextInstallmentNumber!,
          mode: mergeMode,
          reason: 'ترحيل متبقي عند التسديد',
          pin: pin,
        );
        if (!context.mounted) return;
        deferRes.fold(
          (failure) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'تم تسجيل الدفعة، لكن تعذر ترحيل المتبقي: ${failure.message}',
                ),
                backgroundColor: Colors.orange,
              ),
            );
          },
          (_) {},
        );
      }

      if (isFullSettlement) {
        final result = await showPromissoryNoteDeliveryDialog(context);
        if (result != null && context.mounted) {
          await getIt<InstallmentsFacade>().markPromissoryNoteDelivered(
            contractId: cubit.contractId,
            delivered: result != PromissoryNoteDeliveryResult.inSafe,
            deliveredAt: result == PromissoryNoteDeliveryResult.delivered ? DateTime.now() : null,
            hasNote: result != PromissoryNoteDeliveryResult.noReceipt,
          );
        }
      }

      if (!context.mounted) return;
      Uri? receiptWhatsAppUri;
      try {
        if (getIt.isRegistered<InstallmentsFacade>() &&
            getIt.isRegistered<CustomerRepository>()) {
          final facade = getIt<InstallmentsFacade>();
          final contractRes = await facade.getContract(cubit.contractId);
          final updatedContract = contractRes.fold((_) => null, (c) => c);
          if (updatedContract != null) {
            final custRes = await getIt<CustomerRepository>().getCustomerById(
              updatedContract.customerId,
            );
            final cust = custRes.fold((_) => null, (c) => c);
            if (cust != null) {
              final storeName = ReceiptSettingsService.current.storeName.trim();
              receiptWhatsAppUri =
                  InstallmentWhatsAppHelper.buildPaymentReceiptWhatsAppUri(
                phone: cust.phone,
                customerName: cust.name,
                paidAmountPiasters: amountPiasters,
                remainingAfterPiasters: updatedContract.remainingPiasters,
                nextDueDate: updatedContract.remainingPiasters > 0
                    ? updatedContract.nextDueDate
                    : null,
                storeName: storeName.isNotEmpty ? storeName : 'متجر بيعة',
              );
            }
          }
        }
      } catch (_) {}

      if (!context.mounted) return;
      if (_autoSettings.autoOpenWhatsAppReceiptAfterPayment &&
          receiptWhatsAppUri != null) {
        try {
          await launchUrl(
            receiptWhatsAppUri,
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {}
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('تم تسجيل الدفعة بنجاح'),
          backgroundColor: Colors.green,
          duration: Duration(seconds: receiptWhatsAppUri != null ? 6 : 3),
          action: receiptWhatsAppUri != null
              ? SnackBarAction(
                  label: 'إرسال إيصال واتساب',
                  textColor: Colors.white,
                  onPressed: () {
                    launchUrl(
                      receiptWhatsAppUri!,
                      mode: LaunchMode.externalApplication,
                    );
                  },
                )
              : null,
        ),
      );
      Navigator.of(context).pop(true);
    }
  }
}
