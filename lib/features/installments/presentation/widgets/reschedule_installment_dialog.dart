import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../auth/data/datasources/auth_local_data_source.dart';
import '../../data/services/manager_pin_service.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/services/installment_calculator.dart';

class RescheduleInstallmentSubmission {
  final int newInstallmentsCount;
  final int newIntervalDays;
  final DateTime newFirstDueDate;
  final int extensionFeePiasters;
  final String? notes;
  final String pin;

  const RescheduleInstallmentSubmission({
    required this.newInstallmentsCount,
    required this.newIntervalDays,
    required this.newFirstDueDate,
    required this.extensionFeePiasters,
    this.notes,
    required this.pin,
  });
}

class RescheduleInstallmentDialog extends StatefulWidget {
  final CustomerInstallmentEntity contract;
  final int preservedPaidCount;
  final bool isPinRequired;

  const RescheduleInstallmentDialog({
    super.key,
    required this.contract,
    required this.preservedPaidCount,
    required this.isPinRequired,
  });

  @override
  State<RescheduleInstallmentDialog> createState() =>
      _RescheduleInstallmentDialogState();
}

class _RescheduleInstallmentDialogState
    extends State<RescheduleInstallmentDialog> {
  late int _selectedIntervalPreset; // 0=monthly, 7=weekly, 10=10d, 15=15d, -1=custom
  final _customIntervalCtrl = TextEditingController(text: '30');
  late final TextEditingController _countCtrl;
  final _feeCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  bool _feeIsPercent = false;
  late DateTime _firstDueDate;
  bool _pinChecked = false;
  bool _isPinSet = true;
  bool _isCurrentUserAdmin = false;
  String? _error;

  int get _maxAllowedNewInstallments =>
      (120 - widget.preservedPaidCount).clamp(1, 120);

  @override
  void initState() {
    super.initState();
    final currentInterval = widget.contract.intervalDays;
    if (currentInterval <= 0) {
      _selectedIntervalPreset = 0;
    } else if (currentInterval == 7 ||
        currentInterval == 10 ||
        currentInterval == 15) {
      _selectedIntervalPreset = currentInterval;
    } else {
      _selectedIntervalPreset = -1;
      _customIntervalCtrl.text = '$currentInterval';
    }

    final remainingCountEstimate = widget.contract.monthlyAmountPiasters > 0
        ? (widget.contract.remainingPiasters /
                widget.contract.monthlyAmountPiasters)
            .ceil()
            .clamp(1, _maxAllowedNewInstallments)
        : 3.clamp(1, _maxAllowedNewInstallments);
    final suggestedCount = (remainingCountEstimate + 1)
        .clamp(1, _maxAllowedNewInstallments);
    _countCtrl = TextEditingController(text: '$suggestedCount');

    _firstDueDate = InstallmentCalculator.addInstallmentInterval(
      DateTime.now(),
      1,
      intervalDays: _effectiveIntervalDays,
    );

    _countCtrl.addListener(() => setState(() {}));
    _feeCtrl.addListener(() => setState(() {}));
    _customIntervalCtrl.addListener(() => setState(() {}));
    _checkPinStatus();
  }

  @override
  void dispose() {
    _customIntervalCtrl.dispose();
    _countCtrl.dispose();
    _feeCtrl.dispose();
    _notesCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  int get _effectiveIntervalDays {
    if (_selectedIntervalPreset >= 0) return _selectedIntervalPreset;
    final parsed = int.tryParse(_customIntervalCtrl.text.trim()) ?? 30;
    return parsed < 1 ? 1 : parsed;
  }

  int get _parsedCount {
    final c = int.tryParse(_countCtrl.text.trim()) ?? 0;
    return c;
  }

  int get _extensionFeePiasters {
    final raw = double.tryParse(_feeCtrl.text.trim()) ?? 0;
    if (raw <= 0) return 0;
    if (_feeIsPercent) {
      return ((widget.contract.remainingPiasters * raw) / 100.0).round();
    }
    return (raw * 100).round();
  }

  Future<void> _checkPinStatus() async {
    if (!widget.isPinRequired) {
      _pinChecked = true;
      _isPinSet = true;
      return;
    }
    bool pinSet = true;
    bool isAdmin = false;
    try {
      if (getIt.isRegistered<ManagerPinService>()) {
        pinSet = await getIt<ManagerPinService>().isPinSet();
      }
      if (getIt.isRegistered<FeatureGate>()) {
        isAdmin = await getIt<FeatureGate>().isCurrentUserAdmin();
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _pinChecked = true;
      _isPinSet = pinSet;
      _isCurrentUserAdmin = isAdmin;
    });
  }

  Future<void> _openSetManagerPinDialog() async {
    final pin1Ctrl = TextEditingController();
    final pin2Ctrl = TextEditingController();
    String? dlgErr;
    final savedPin = await showDialog<String>(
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
              const Text(
                'أدخل الرقم السري للمدير (4 إلى 12 رقم/حرف) لاعتماد عمليات التقسيط:',
                style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pin1Ctrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'الرقم السري الجديد',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pin2Ctrl,
                obscureText: true,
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
                  final user = await getIt<AuthLocalDataSource>().getCachedUser();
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
    pin1Ctrl.dispose();
    pin2Ctrl.dispose();
    if (savedPin != null && mounted) {
      setState(() {
        _isPinSet = true;
        _pinCtrl.text = savedPin;
        _error = null;
      });
    }
  }

  Future<void> _pickFirstDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _firstDueDate,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
    if (picked != null && mounted) {
      setState(() {
        _firstDueDate = DateTime(picked.year, picked.month, picked.day);
      });
    }
  }

  void _onIntervalPresetChanged(int preset) {
    setState(() {
      _selectedIntervalPreset = preset;
      _firstDueDate = InstallmentCalculator.addInstallmentInterval(
        DateTime.now(),
        1,
        intervalDays: _effectiveIntervalDays,
      );
    });
  }

  void _submit() {
    final count = _parsedCount;
    if (count < 1) {
      setState(() => _error = 'عدد الأقساط الجديدة يجب أن يكون 1 على الأقل');
      return;
    }
    if (count > _maxAllowedNewInstallments) {
      setState(
        () => _error =
            'الحد الأقصى المتاح للأقساط الجديدة هو $_maxAllowedNewInstallments (حتى لا يتجاوز إجمالي العقد 120 قسطاً)',
      );
      return;
    }
    final rawFee = double.tryParse(_feeCtrl.text.trim()) ?? 0;
    if (rawFee < 0) {
      setState(() => _error = 'رسوم التمديد لا يمكن أن تكون سالبة');
      return;
    }
    if (_selectedIntervalPreset == -1) {
      final custom = int.tryParse(_customIntervalCtrl.text.trim()) ?? 0;
      if (custom < 1) {
        setState(() => _error = 'الرجاء إدخال عدد أيام صحيح للدورية المخصصة');
        return;
      }
    }
    if (widget.isPinRequired && _pinCtrl.text.trim().isEmpty) {
      setState(
        () => _error = 'الرجاء إدخال الرقم السري للمدير (PIN) لتأكيد التمديد',
      );
      return;
    }

    Navigator.of(context).pop(
      RescheduleInstallmentSubmission(
        newInstallmentsCount: count,
        newIntervalDays: _effectiveIntervalDays,
        newFirstDueDate: _firstDueDate,
        extensionFeePiasters: _extensionFeePiasters,
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        pin: _pinCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = _parsedCount < 1 ? 1 : _parsedCount;
    final interval = _effectiveIntervalDays;
    final feePiasters = _extensionFeePiasters;
    final totalRescheduled = widget.contract.remainingPiasters + feePiasters;
    final perInstallmentPiasters = totalRescheduled ~/ count;
    final previewEndDate = count <= 1
        ? _firstDueDate
        : InstallmentCalculator.addInstallmentInterval(
            _firstDueDate,
            count - 1,
            intervalDays: interval,
          );

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
      contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.event_repeat_rounded, color: AppColors.primary),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'تمديد المدة / إعادة جدولة العقد',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                  ),
                ),
                Text(
                  'الحفاظ على الأقساط المدفوعة وإعادة جدولة الرصيد المتبقي فقط',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: Colors.grey,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Remaining balance summary banner
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'الرصيد المتبقي الحالي على العميل',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${Money(widget.contract.remainingPiasters).toDisplay()} ج.م',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.success.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${widget.preservedPaidCount} أقساط مدفوعة محفوظة',
                        style: const TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: AppColors.success,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // New installments count
              TextField(
                controller: _countCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: 'عدد الأقساط الجديدة للمبلغ المتبقي',
                  helperText:
                      'الحد الأقصى المتاح: $_maxAllowedNewInstallments قسط (إجمالي العقد ≤ 120)',
                  prefixIcon: const Icon(Icons.format_list_numbered_rounded),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Frequency selection
              const Text(
                'دورية السداد الجديدة',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _intervalChip(0, 'شهري'),
                  _intervalChip(7, 'أسبوعي (7 أيام)'),
                  _intervalChip(10, 'كل 10 أيام'),
                  _intervalChip(15, 'نصف شهري (15 يوم)'),
                  _intervalChip(-1, 'مخصص بالأيام'),
                ],
              ),
              if (_selectedIntervalPreset == -1) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _customIntervalCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: 'عدد الأيام بين كل قسط وآخر',
                    suffixText: 'يوم',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),

              // Extension fee (optional)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _feeCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: _feeIsPercent
                            ? 'نسبة رسوم/فائدة التمديد (%)'
                            : 'رسوم/فائدة تمديد إضافية (اختياري)',
                        suffixText: _feeIsPercent ? '%' : 'ج.م',
                        helperText: 'الافتراضي 0 بدون أي زيادة',
                        prefixIcon: const Icon(Icons.add_card_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment<bool>(
                        value: false,
                        label: Text(
                          'مبلغ ثابت',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 12),
                        ),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        label: Text(
                          'نسبة %',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 12),
                        ),
                      ),
                    ],
                    selected: {_feeIsPercent},
                    onSelectionChanged: (s) {
                      setState(() => _feeIsPercent = s.first);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // First due date after reschedule
              InkWell(
                onTap: _pickFirstDueDate,
                borderRadius: BorderRadius.circular(12),
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'تاريخ استحقاق أول قسط بعد التمديد',
                    prefixIcon: const Icon(Icons.calendar_today_rounded),
                    suffixIcon: const Icon(Icons.edit_calendar_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    DateFormat('yyyy/MM/dd').format(_firstDueDate),
                    style: const TextStyle(
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Live preview box
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'معاينة الجدولة الجديدة',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'الإجمالي المُعاد جدولته:',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                        ),
                        Text(
                          '${Money(totalRescheduled).toDisplay()} ج.م',
                          style: const TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'قيمة القسط الجديد:',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                        ),
                        Text(
                          '${Money(perInstallmentPiasters).toDisplay()} ج.م × $count',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'تاريخ انتهاء العقد الجديد:',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                        ),
                        Text(
                          DateFormat('yyyy/MM/dd').format(previewEndDate),
                          style: const TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Notes
              TextField(
                controller: _notesCtrl,
                decoration: InputDecoration(
                  labelText: 'ملاحظات التمديد (اختياري)',
                  prefixIcon: const Icon(Icons.notes_rounded),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),

              // Manager PIN section
              if (widget.isPinRequired && _pinChecked && !_isPinSet) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            color: AppColors.warning,
                            size: 20,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'لم يتم تعيين كلمة سر المدير (PIN) بعد',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _isCurrentUserAdmin
                            ? 'يرجى تعيين كلمة سر المدير الآن لإتمام إعادة جدولة العقد.'
                            : 'يرجى مراجعة المدير لتعيين كلمة سر المدير أولاً قبل إتمام إعادة الجدولة.',
                        style: const TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 12,
                        ),
                      ),
                      if (_isCurrentUserAdmin) ...[
                        const SizedBox(height: 10),
                        ElevatedButton.icon(
                          onPressed: _openSetManagerPinDialog,
                          icon: const Icon(Icons.lock_reset_rounded, size: 18),
                          label: const Text(
                            'تعيين كلمة سر المدير الآن',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else if (widget.isPinRequired) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _pinCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'الرقم السري للمدير (PIN)',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],

              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    color: AppColors.error,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onPressed:
              (widget.isPinRequired && _pinChecked && !_isPinSet) ? null : _submit,
          icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
          label: const Text(
            'اعتماد التمديد وإعادة الجدولة',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  Widget _intervalChip(int value, String label) {
    final selected = _selectedIntervalPreset == value;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      selected: selected,
      onSelected: (_) => _onIntervalPresetChanged(value),
    );
  }
}

