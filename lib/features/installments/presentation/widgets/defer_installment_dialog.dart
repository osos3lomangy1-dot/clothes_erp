import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../auth/data/datasources/auth_local_data_source.dart';
import '../../data/services/manager_pin_service.dart';
import '../../domain/entities/customer_installment_entity.dart';
import '../../domain/entities/installment_schedule_entry.dart';

class DeferInstallmentSubmission {
  final InstallmentDeferralMode mode;
  final String reason;
  final String pin;
  final DateTime? customDueDate;

  const DeferInstallmentSubmission({
    required this.mode,
    required this.reason,
    required this.pin,
    this.customDueDate,
  });
}

class DeferInstallmentDialog extends StatefulWidget {
  final InstallmentScheduleEntry entry;
  final bool isPinRequired;
  final bool isPartiallyPaid;
  final int paidPiasters;

  const DeferInstallmentDialog({
    super.key,
    required this.entry,
    required this.isPinRequired,
    this.isPartiallyPaid = false,
    this.paidPiasters = 0,
  });

  @override
  State<DeferInstallmentDialog> createState() => _DeferInstallmentDialogState();
}

class _DeferInstallmentDialogState extends State<DeferInstallmentDialog> {
  InstallmentDeferralMode _mode = InstallmentDeferralMode.shiftRemaining;
  late DateTime _customDueDate;
  final _reasonCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  bool _pinChecked = false;
  bool _isPinSet = true;
  bool _isCurrentUserAdmin = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _mode = (widget.isPartiallyPaid && widget.paidPiasters > 0)
        ? InstallmentDeferralMode.mergeRemainderIntoLast
        : InstallmentDeferralMode.customDate;
    _customDueDate = widget.entry.dueDate.add(const Duration(days: 7));
    _checkPinStatus();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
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
                style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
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

  void _submit() {
    if (_reasonCtrl.text.trim().isEmpty) {
      setState(() => _error = 'يرجى إدخال سبب ترحيل القسط');
      return;
    }
    if (widget.isPinRequired && _pinCtrl.text.trim().isEmpty) {
      setState(() => _error = 'يرجى إدخال الرقم السري للمدير (PIN)');
      return;
    }
    Navigator.of(context).pop(
      DeferInstallmentSubmission(
        mode: _mode,
        reason: _reasonCtrl.text.trim(),
        pin: _pinCtrl.text.trim(),
        customDueDate:
            _mode == InstallmentDeferralMode.customDate ? _customDueDate : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dueStr = DateFormat('yyyy/MM/dd').format(widget.entry.dueDate);
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.update_rounded, color: Colors.amber.shade800),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'ترحيل القسط رقم #${widget.entry.installmentNumber}',
              style: const TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        'تاريخ الاستحقاق الحالي: $dueStr',
                        style: const TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${Money(widget.entry.amountPiasters).toDisplay()} ج.م',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'طريقة الترحيل:',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<InstallmentDeferralMode>(
                groupValue: _mode,
                onChanged: (v) {
                  if (v != null) setState(() => _mode = v);
                },
                child: Column(
                  children: [
                    if (widget.isPartiallyPaid && widget.paidPiasters > 0) ...[
                      RadioListTile<InstallmentDeferralMode>(
                        key: const Key('defer_merge_remainder_radio'),
                        value: InstallmentDeferralMode.mergeRemainderIntoLast,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'إقفال القسط وترحيل المتبقي على آخر قسط',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          'يُقفل القسط الحالي على ${Money(widget.paidPiasters).toDisplay()} ج.م ويُضاف المتبقي (${Money(widget.entry.amountPiasters - widget.paidPiasters).toDisplay()} ج.م) على قيمة آخر قسط بدون زيادة شهر جديد',
                          style: const TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      ExpansionTile(
                        key: const Key('defer_advanced_options'),
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: EdgeInsets.zero,
                        title: const Text(
                          'خيارات متقدمة',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        children: [
                          RadioListTile<InstallmentDeferralMode>(
                            value: InstallmentDeferralMode.carryRemainderToEnd,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'إقفال القسط على المدفوع وترحيل المتبقي لنهاية العقد',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              'يُقفل القسط الحالي على ${Money(widget.paidPiasters).toDisplay()} ج.م ويُضاف قسط جديد بالمتبقي (${Money(widget.entry.amountPiasters - widget.paidPiasters).toDisplay()} ج.م) بعد آخر قسط',
                              style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                          RadioListTile<InstallmentDeferralMode>(
                            value: InstallmentDeferralMode.customDate,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'تأجيل لتاريخ محدد',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          RadioListTile<InstallmentDeferralMode>(
                            value: InstallmentDeferralMode.shiftRemaining,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'ترحيل الجدول شهراً للأمام',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          RadioListTile<InstallmentDeferralMode>(
                            value: InstallmentDeferralMode.moveToEnd,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'نقل هذا القسط فقط لنهاية العقد بعد آخر قسط',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      RadioListTile<InstallmentDeferralMode>(
                        key: const Key('defer_custom_date_radio'),
                        value: InstallmentDeferralMode.customDate,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'تأجيل لتاريخ محدد',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: const Text(
                          'اختيار تاريخ استحقاق مخصص لهذا القسط فقط مع إعادة ترتيب الجدول زمنياً',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 11.5),
                        ),
                      ),
                      RadioListTile<InstallmentDeferralMode>(
                        key: const Key('defer_shift_remaining_radio'),
                        value: InstallmentDeferralMode.shiftRemaining,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'ترحيل الجدول شهراً للأمام',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: const Text(
                          'يُؤجّل القسط الحالي وكل الأقساط التالية له بمقدار دورية واحدة',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 11.5),
                        ),
                      ),
                      ExpansionTile(
                        key: const Key('defer_advanced_options'),
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: EdgeInsets.zero,
                        title: const Text(
                          'خيارات متقدمة',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        children: [
                          RadioListTile<InstallmentDeferralMode>(
                            value: InstallmentDeferralMode.moveToEnd,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'نقل هذا القسط فقط لنهاية العقد بعد آخر قسط',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: const Text(
                              'تبقى باقي الأقساط في مواعيدها ويُنقل هذا القسط فقط لنهاية الجدول',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_mode == InstallmentDeferralMode.customDate)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8, right: 12, left: 12),
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.event_rounded, size: 18),
                          label: Text(
                            'التاريخ الجديد: ${DateFormat('yyyy/MM/dd').format(_customDueDate)}',
                            style: const TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
                          ),
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: _customDueDate,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null && mounted) {
                              setState(() => _customDueDate = picked);
                            }
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _reasonCtrl,
                decoration: InputDecoration(
                  labelText: 'سبب الترحيل (ظرف طارئ / موافقة العميل) *',
                  prefixIcon: const Icon(Icons.edit_note_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              if (widget.isPinRequired && _pinChecked && !_isPinSet) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isCurrentUserAdmin
                            ? 'لم يتم تعيين كلمة سر المدير بعد. يمكنك تعيينها الآن:'
                            : 'يرجى مراجعة المدير لتعيين كلمة سر المدير أولاً.',
                        style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
                      ),
                      if (_isCurrentUserAdmin) ...[
                        const SizedBox(height: 8),
                        ElevatedButton.icon(
                          onPressed: _openSetManagerPinDialog,
                          icon: const Icon(Icons.key_rounded, size: 16),
                          label: const Text('تعيين كلمة سر المدير الآن', style: TextStyle(fontFamily: 'Cairo', fontSize: 12)),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else if (widget.isPinRequired) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _pinCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'الرقم السري للمدير (PIN) *',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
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
                    fontSize: 12,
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
          ),
          onPressed:
              (widget.isPinRequired && _pinChecked && !_isPinSet) ? null : _submit,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text(
            'تأكيد الترحيل',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}

