import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/services/accounting_period_lock_service.dart';
import '../../../installments/data/services/manager_pin_service.dart';

class PeriodLockCard extends StatefulWidget {
  const PeriodLockCard({super.key});

  @override
  State<PeriodLockCard> createState() => _PeriodLockCardState();
}

class _PeriodLockCardState extends State<PeriodLockCard> {
  DateTime? _lockUntil;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!getIt.isRegistered<AccountingPeriodLockService>()) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final date = await getIt<AccountingPeriodLockService>().getLockUntilDate();
      if (mounted) {
        setState(() {
          _lockUntil = date;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String?> _promptPinIfRequired() async {
    final pinRequired = getIt.isRegistered<ManagerPinService>()
        ? await getIt<ManagerPinService>().isPinRequired()
        : false;
    if (!pinRequired || !mounted) return '';

    final ctrl = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد الرقم السري للمدير'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'الرقم السري (PIN)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return pin;
  }

  Future<void> _pickAndSetLockDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _lockUntil ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    final pin = await _promptPinIfRequired();
    if (pin == null || !mounted) return;

    setState(() => _saving = true);
    try {
      await getIt<AccountingPeriodLockService>().setLockUntilDate(
        lockUntil: picked,
        pin: pin,
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.success,
            content: Text(
              'تم إقفال الفترة المحاسبية حتى ${DateFormat('yyyy/MM/dd').format(picked)}',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.error,
            content: Text(e.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clearLock() async {
    final pin = await _promptPinIfRequired();
    if (pin == null || !mounted) return;

    setState(() => _saving = true);
    try {
      await getIt<AccountingPeriodLockService>().setLockUntilDate(
        lockUntil: null,
        pin: pin,
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: AppColors.success,
            content: Text('تم إلغاء قفل الفترة المحاسبية (مفتوح)'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.error,
            content: Text(e.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLocked = _lockUntil != null;
    final statusColor = isLocked ? AppColors.warning : AppColors.success;
    final statusText = isLocked
        ? 'مغلق حتى ${DateFormat('yyyy/MM/dd').format(_lockUntil!)}'
        : 'مفتوح';

    return Card(
      key: const Key('accounting_period_lock_card'),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.outlineVariant),
      ),
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: _loading
            ? const SizedBox(
                height: 44,
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            : Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      isLocked ? Icons.lock_clock_rounded : Icons.lock_open_rounded,
                      color: statusColor,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'قفل الفترة المحاسبية',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'الحالة: $statusText — يمنع تعديل أو إضافة مرتجعات ومصروفات ومشتريات وسحوبات قبل هذا التاريخ (ولا يمنع تحصيل الأقساط اليوم).',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('period_lock_set_btn'),
                        onPressed: _saving ? null : _pickAndSetLockDate,
                        icon: const Icon(Icons.date_range_rounded, size: 16),
                        label: Text(isLocked ? 'تعديل التاريخ' : 'تحديد تاريخ الإقفال'),
                      ),
                      if (isLocked)
                        TextButton.icon(
                          key: const Key('period_lock_clear_btn'),
                          onPressed: _saving ? null : _clearLock,
                          icon: const Icon(Icons.lock_open_rounded, size: 16),
                          label: const Text('إلغاء الإقفال'),
                        ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

