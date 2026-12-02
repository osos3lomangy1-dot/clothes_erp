import 'package:dartz/dartz.dart' hide State;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/features/feature_gate.dart';
import '../../../../core/utils/money.dart';
import '../../../auth/data/datasources/auth_local_data_source.dart';
import '../../../customers/domain/entities/customer_entity.dart';
import '../../../installments/data/services/manager_pin_service.dart';
import '../../../installments/domain/entities/customer_installments_summary.dart';
import '../../../installments/domain/entities/installment_plan_entity.dart';
import '../../../installments/domain/facades/installments_facade.dart';
import '../../../installments/domain/services/customer_credit_score.dart';
import '../../../installments/domain/services/installment_calculator.dart';

class InstallmentCheckoutConfig {
  final String? planId;
  final int downPaymentPiasters;
  final int interestBp;
  final InstallmentInterestModel interestModel;
  final int durationMonths;
  final int intervalDays;
  final String pin;
  final bool isCustom;
  final String? secondaryPhone;
  final String? guarantorName;
  final String? guarantorPhone;
  final DateTime? firstDueDate;
  final int waivedPiasters;

  const InstallmentCheckoutConfig({
    this.planId,
    required this.downPaymentPiasters,
    required this.interestBp,
    required this.interestModel,
    required this.durationMonths,
    this.intervalDays = 0,
    required this.pin,
    this.isCustom = false,
    this.secondaryPhone,
    this.guarantorName,
    this.guarantorPhone,
    this.firstDueDate,
    this.waivedPiasters = 0,
  });
}

class InstallmentCheckoutDialog extends StatefulWidget {
  final List<InstallmentPlanEntity> plans;
  final int totalPiasters;
  final bool pinRequired;
  final CustomerEntity? customer;

  const InstallmentCheckoutDialog({
    super.key,
    required this.plans,
    required this.totalPiasters,
    required this.pinRequired,
    this.customer,
  });

  @override
  State<InstallmentCheckoutDialog> createState() =>
      _InstallmentCheckoutDialogState();
}

class _InstallmentCheckoutDialogState extends State<InstallmentCheckoutDialog> {
  bool _isCustomMode = false;
  InstallmentPlanEntity? _selectedPlan;
  InstallmentInterestModel _selectedModel =
      InstallmentInterestModel.percentTotal;
  int _selectedIntervalPreset = 0;
  late final TextEditingController _downPaymentCtrl;
  late final TextEditingController _customMonthsCtrl;
  late final TextEditingController _customInterestPctCtrl;
  late final TextEditingController _customIntervalDaysCtrl;
  final _pinCtrl = TextEditingController();
  final _secondaryPhoneCtrl = TextEditingController();
  final _guarantorNameCtrl = TextEditingController();
  final _guarantorPhoneCtrl = TextEditingController();
  final _waiverCtrl = TextEditingController(text: '0');
  DateTime? _customFirstDueDate;
  final _downPaymentKey = GlobalKey();
  final _monthsKey = GlobalKey();
  final _pinKey = GlobalKey();
  String? _error;
  bool _isValidating = false;

  void _showValidationError(String message, {GlobalKey? targetKey}) {
    setState(() => _error = message);
    if (targetKey == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = targetKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 250),
          alignment: 0.3,
        );
      }
    });
  }
  bool _pinChecked = false;
  bool _isPinSet = true;
  bool _isCurrentUserAdmin = false;
  List<({String name, String phone})> _savedGuarantors = const [];

  Future<void> _loadSavedGuarantors() async {
    try {
      if (!getIt.isRegistered<InstallmentsFacade>()) return;
      final list = await getIt<InstallmentsFacade>().getSavedGuarantors(
        customerId: widget.customer?.id,
      );
      if (!mounted || list.isEmpty) return;
      setState(() => _savedGuarantors = list);
    } catch (_) {}
  }

  void _syncIntervalFromPlan(InstallmentPlanEntity? plan) {
    final days = plan?.intervalDays ?? 0;
    if (days <= 0) {
      _selectedIntervalPreset = 0;
    } else if (days == 7 || days == 15) {
      _selectedIntervalPreset = days;
    } else {
      _selectedIntervalPreset = -1;
      _customIntervalDaysCtrl.text = '$days';
    }
  }

  Future<void> _checkPinStatus() async {
    if (!widget.pinRequired) {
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
          title: Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'تعيين كلمة سر المدير (PIN)',
                  style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pin1Ctrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'الرقم السري الجديد (4 أرقام على الأقل)',
                  labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pin2Ctrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'تأكيد الرقم السري',
                  labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              if (dlgErr != null) ...[
                const SizedBox(height: 8),
                Text(
                  dlgErr!,
                  style: const TextStyle(fontFamily: 'Cairo', color: AppColors.error, fontSize: 12),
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
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                final p1 = pin1Ctrl.text.trim();
                final p2 = pin2Ctrl.text.trim();
                if (p1.length < 4) {
                  setDlgState(() => dlgErr = 'يجب أن يتكون الرقم السري من 4 أرقام على الأقل');
                  return;
                }
                if (p1 != p2) {
                  setDlgState(() => dlgErr = 'الرقمان غير متطابقين');
                  return;
                }
                final userId = getIt.isRegistered<AuthLocalDataSource>()
                    ? ((await getIt<AuthLocalDataSource>().getCachedUser())?.id ?? 'admin')
                    : 'admin';
                final res = await getIt<ManagerPinService>().setPin(pin: p1, userId: userId);
                if (!ctx.mounted) return;
                res.fold(
                  (f) => setDlgState(() => dlgErr = f.message),
                  (_) => Navigator.pop(ctx, p1),
                );
              },
              child: const Text('حفظ', style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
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

  @override
  void initState() {
    super.initState();
    _loadSavedGuarantors();
    if (widget.plans.isEmpty) {
      _isCustomMode = true;
      _selectedPlan = null;
    } else {
      _isCustomMode = false;
      _selectedPlan = widget.plans.first;
    }

    final initialDown = (_selectedPlan != null && _selectedPlan!.downPaymentPiasters > 0)
        ? (_selectedPlan!.downPaymentPiasters / 100).toStringAsFixed(0)
        : '0';

    _downPaymentCtrl = TextEditingController(text: initialDown);
    _customMonthsCtrl = TextEditingController(text: '6');
    _customInterestPctCtrl = TextEditingController(text: '10');
    _customIntervalDaysCtrl = TextEditingController(text: '7');
    _syncIntervalFromPlan(_selectedPlan);
    _checkPinStatus();

    _downPaymentCtrl.addListener(() => setState(() {}));
    _customMonthsCtrl.addListener(() => setState(() {}));
    _customInterestPctCtrl.addListener(() => setState(() {}));
    _customIntervalDaysCtrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _downPaymentCtrl.dispose();
    _customMonthsCtrl.dispose();
    _customInterestPctCtrl.dispose();
    _customIntervalDaysCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  String _modelLabel(InstallmentInterestModel m, double interestPct) {
    switch (m) {
      case InstallmentInterestModel.percentTotal:
        return 'نسبة إجمالية من أصل الدين ($interestPct%)';
      case InstallmentInterestModel.percentMonthly:
        return 'نسبة شهرية ($interestPct% شهرياً)';
      case InstallmentInterestModel.fixed:
        return 'زيادة تقسيط ثابتة ($interestPct ج.م)';
    }
  }

  void _onPlanChanged(InstallmentPlanEntity newPlan) {
    setState(() {
      _selectedPlan = newPlan;
      _syncIntervalFromPlan(newPlan);
      if (newPlan.downPaymentPiasters > 0) {
        _downPaymentCtrl.text =
            (newPlan.downPaymentPiasters / 100).toStringAsFixed(0);
      }
    });
  }

  String _normalizeDigits(String raw) {
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final rune in raw.trim().runes) {
      final ch = String.fromCharCode(rune);
      final idxAr = arabicDigits.indexOf(ch);
      if (idxAr != -1) {
        buf.write(idxAr);
      } else {
        final idxFa = persianDigits.indexOf(ch);
        if (idxFa != -1) {
          buf.write(idxFa);
        } else if (ch == '٫' || ch == ',') {
          buf.write('.');
        } else {
          buf.write(ch);
        }
      }
    }
    return buf.toString();
  }

  Future<void> _submit() async {
    final downDouble =
        double.tryParse(_normalizeDigits(_downPaymentCtrl.text)) ?? 0;
    final downPaymentPiasters = (downDouble * 100).round();
    final waiverDouble =
        double.tryParse(_normalizeDigits(_waiverCtrl.text)) ?? 0;
    final waivedPiasters = waiverDouble > 0 ? (waiverDouble * 100).round() : 0;

    if (downPaymentPiasters < 0) {
      _showValidationError(
        'الدفعة المقدمة لا يمكن أن تكون سالبة',
        targetKey: _downPaymentKey,
      );
      return;
    }
    if (downPaymentPiasters >= widget.totalPiasters) {
      _showValidationError(
        'الدفعة المقدمة يجب أن تكون أقل من إجمالي الفاتورة (${Money(widget.totalPiasters).toDisplay()} ج.م)',
        targetKey: _downPaymentKey,
      );
      return;
    }
    if (waiverDouble < 0) {
      _showValidationError('خصم السماح لا يمكن أن يكون سالباً');
      return;
    }

    int durationMonths = 6;
    int interestBp = 0;

    if (_isCustomMode) {
      final months = int.tryParse(_normalizeDigits(_customMonthsCtrl.text));
      if (months == null || months < 1 || months > 120) {
        _showValidationError(
          'عدد الأقساط يجب أن يكون بين 1 و 120 قسطاً',
          targetKey: _monthsKey,
        );
        return;
      }
      final interest =
          double.tryParse(_normalizeDigits(_customInterestPctCtrl.text));
      if (interest == null || interest < 0 || interest > 200) {
        _showValidationError(
          'نسبة التقسيط يجب أن تكون بين 0% و 200%',
          targetKey: _monthsKey,
        );
        return;
      }
      durationMonths = months;
      interestBp = (interest * 100).round();
    } else {
      if (_selectedPlan == null) {
        _showValidationError('يرجى اختيار خطة تقسيط معتمدة أو التبديل لخطة مخصصة');
        return;
      }
      durationMonths = _selectedPlan!.durationMonths;
      interestBp = _selectedPlan!.interestBp;
    }

    int intervalDays = 0;
    if (_selectedIntervalPreset == -1) {
      final parsedDays = int.tryParse(_customIntervalDaysCtrl.text.trim());
      if (parsedDays == null || parsedDays < 1 || parsedDays > 365) {
        _showValidationError(
          'الفاصل الزمني بين الأقساط يجب أن يكون بين يوم و 365 يوماً',
        );
        return;
      }
      intervalDays = parsedDays;
    } else {
      intervalDays = _selectedIntervalPreset;
    }

    if (widget.pinRequired && _pinCtrl.text.trim().isEmpty) {
      _showValidationError(
        'الرجاء إدخال الرقم السري (PIN) للمدير',
        targetKey: _pinKey,
      );
      return;
    }

    // Pre-verify PIN right here so if wrong, the dialog stays open and doesn't trigger checkout!
    if (widget.pinRequired || _pinCtrl.text.trim().isNotEmpty) {
      setState(() {
        _isValidating = true;
        _error = null;
      });

      if (getIt.isRegistered<ManagerPinService>()) {
        final pinResult = await getIt<ManagerPinService>().verifyPin(
          pin: _pinCtrl.text.trim(),
          operation: 'create_contract',
        );
        if (!mounted) return;
        if (!pinResult.ok) {
          setState(() => _isValidating = false);
          _showValidationError(
            pinResult.error ?? 'الرقم السري للمدير غير صحيح',
            targetKey: _pinKey,
          );
          return;
        }
      }
      setState(() => _isValidating = false);
    }

    if (!mounted) return;
    Navigator.pop(
      context,
      InstallmentCheckoutConfig(
        planId: _isCustomMode ? null : _selectedPlan?.id,
        downPaymentPiasters: downPaymentPiasters,
        interestBp: interestBp,
        interestModel: _selectedModel,
        durationMonths: durationMonths,
        intervalDays: intervalDays,
        pin: _pinCtrl.text.trim(),
        isCustom: _isCustomMode,
        secondaryPhone: _secondaryPhoneCtrl.text.trim().isNotEmpty
            ? _secondaryPhoneCtrl.text.trim()
            : null,
        guarantorName: _guarantorNameCtrl.text.trim().isNotEmpty
            ? _guarantorNameCtrl.text.trim()
            : null,
        guarantorPhone: _guarantorPhoneCtrl.text.trim().isNotEmpty
            ? _guarantorPhoneCtrl.text.trim()
            : null,
        firstDueDate: _customFirstDueDate,
        waivedPiasters: waivedPiasters,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Live calculation for preview
    final downDouble =
        double.tryParse(_normalizeDigits(_downPaymentCtrl.text)) ?? 0;
    final downPiasters = (downDouble * 100).round().clamp(0, widget.totalPiasters);
    final financedPiasters = (widget.totalPiasters - downPiasters).clamp(0, widget.totalPiasters);

    final int effectiveDuration = _isCustomMode
        ? (int.tryParse(_normalizeDigits(_customMonthsCtrl.text)) ?? 6)
            .clamp(1, 120)
        : (_selectedPlan?.durationMonths ?? 6);

    final double effectiveInterestPct = _isCustomMode
        ? (double.tryParse(_normalizeDigits(_customInterestPctCtrl.text)) ??
                0.0)
            .clamp(0.0, 200.0)
        : ((_selectedPlan?.interestBp ?? 0) / 100.0);

    final int effectiveInterestBp = (effectiveInterestPct * 100).round().clamp(0, 20000);

    final int effectiveIntervalDays = _selectedIntervalPreset == -1
        ? (int.tryParse(_normalizeDigits(_customIntervalDaysCtrl.text)) ?? 7)
            .clamp(1, 365)
        : _selectedIntervalPreset;

    final scheduleResult = InstallmentCalculator.calculateSchedule(
      principalPiasters: widget.totalPiasters,
      durationMonths: effectiveDuration,
      interestModel: _selectedModel,
      interestValue: effectiveInterestBp,
      downPaymentPiasters: downPiasters,
      startDate: DateTime.now(),
      intervalDays: effectiveIntervalDays,
    );

    int totalInterestPiasters = 0;
    int monthlyAmountPiasters = 0;
    DateTime firstDueDate = InstallmentCalculator.addInstallmentInterval(
      DateTime.now(),
      1,
      intervalDays: effectiveIntervalDays,
    );
    scheduleResult.fold((_) {}, (entries) {
      if (entries.isNotEmpty) {
        totalInterestPiasters = entries.fold<int>(0, (s, e) => s + e.interestComponentPiasters);
        monthlyAmountPiasters = entries.first.amountPiasters;
        firstDueDate = entries.first.dueDate;
      }
    });

    final waiverDouble =
        double.tryParse(_normalizeDigits(_waiverCtrl.text)) ?? 0;
    final rawWaiverPiasters =
        waiverDouble > 0 ? (waiverDouble * 100).round() : 0;
    final grossFinancedPiasters = financedPiasters + totalInterestPiasters;
    final effectiveWaiverPiasters =
        rawWaiverPiasters.clamp(0, grossFinancedPiasters);
    final netFinancedPiasters = grossFinancedPiasters - effectiveWaiverPiasters;
    if (effectiveWaiverPiasters > 0 && effectiveDuration > 0) {
      monthlyAmountPiasters = netFinancedPiasters ~/ effectiveDuration;
    }

    final totalObligationPiasters = downPiasters + netFinancedPiasters;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.payments_rounded, color: AppColors.primary, size: 22),
          ),
          const SizedBox(width: 10),
          const Text(
            'تفاصيل البيع بالتقسيط',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.bold,
              fontSize: 18,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
              // Customer Credit Assessment Banner
              if (widget.customer != null &&
                  widget.customer!.id.isNotEmpty &&
                  getIt.isRegistered<InstallmentsFacade>()) ...[
                FutureBuilder<Either<Failure, CustomerCreditAssessment>>(
                  future: getIt<InstallmentsFacade>()
                      .getCustomerCreditAssessment(widget.customer!.id),
                  builder: (context, snapshot) {
                    final assessment =
                        snapshot.data?.fold((_) => null, (a) => a);
                    if (assessment == null) return const SizedBox.shrink();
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
                      key: const Key('checkout_credit_assessment_banner'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: color.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(icon, color: color, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  assessment.badgeLabel,
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.bold,
                                    color: color,
                                  ),
                                ),
                                Text(
                                  assessment.reasonSummary,
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 11.5,
                                    color: color,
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
              // Customer Existing Obligations Alert
              if (widget.customer != null) ...[
                FutureBuilder<Either<Failure, List<CustomerInstallmentsSummary>>>(
                  future: getIt<InstallmentsFacade>().getGroupedByCustomer(now: DateTime.now()),
                  builder: (context, snapshot) {
                    final summaries = snapshot.data?.getOrElse(() => []) ?? [];
                    final customerSummary = summaries
                        .where((s) => s.customerId == widget.customer!.id)
                        .firstOrNull;
                    if (customerSummary == null) return const SizedBox.shrink();

                    return Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            color: AppColors.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'للعلم: العميل لديه ${customerSummary.contractsCount} عقد/عقود نشطة (يمكنك إنشاء عقد جديد عادي)\n'
                              'متبقي: ${Money(customerSummary.totalRemainingPiasters).toDisplay()} ج.م | '
                              'قسط شهري: ${Money(customerSummary.totalMonthlyAmountPiasters).toDisplay()} ج.م',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.onSurface,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],

              // Mode Switcher (Approved Plans vs Custom Plan)
              if (widget.plans.isNotEmpty) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              _isCustomMode = false;
                              if (_selectedPlan == null && widget.plans.isNotEmpty) {
                                _selectedPlan = widget.plans.first;
                              }
                            });
                          },
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: !_isCustomMode ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: !_isCustomMode
                                  ? [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: 0.05),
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
                                  Icons.view_timeline_outlined,
                                  size: 16,
                                  color: !_isCustomMode ? AppColors.primary : AppColors.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'خطط معتمدة',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 12,
                                    fontWeight: !_isCustomMode ? FontWeight.bold : FontWeight.normal,
                                    color: !_isCustomMode ? AppColors.primary : AppColors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: () => setState(() => _isCustomMode = true),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: _isCustomMode ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: _isCustomMode
                                  ? [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: 0.05),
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
                                  Icons.tune_rounded,
                                  size: 16,
                                  color: _isCustomMode ? AppColors.primary : AppColors.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'تقسيط مخصص فوري',
                                  style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 12,
                                    fontWeight: _isCustomMode ? FontWeight.bold : FontWeight.normal,
                                    color: _isCustomMode ? AppColors.primary : AppColors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, color: AppColors.primary, size: 18),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'لا توجد خطط تقسيط مسبقة. يمكنك إدخال تفاصيل التقسيط المخصص مباشرة:',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 11.5, color: AppColors.onSurface),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // Approved Plan Selector
              if (!_isCustomMode && widget.plans.isNotEmpty) ...[
                DropdownButtonFormField<InstallmentPlanEntity>(
                  isExpanded: true,
                  initialValue: _selectedPlan ?? widget.plans.first,
                  decoration: InputDecoration(
                    labelText: 'خطة التقسيط',
                    labelStyle: const TextStyle(fontFamily: 'Cairo'),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    prefixIcon: const Icon(Icons.view_timeline_outlined),
                  ),
                  items: widget.plans
                      .map((p) => DropdownMenuItem(
                            value: p,
                            child: Text(
                              '${p.name} (${p.durationMonths} شهور - نسبة ${p.interestBp / 100}%)',
                              style: const TextStyle(fontFamily: 'Cairo'),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) _onPlanChanged(v);
                  },
                ),
                const SizedBox(height: 12),
              ],

              // Custom Plan Inputs (Months & Interest Rate)
              if (_isCustomMode) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: _monthsKey,
                        controller: _customMonthsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: effectiveIntervalDays == 0
                              ? 'مدة التقسيط (شهور) *'
                              : 'عدد الأقساط *',
                          labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 13),
                          helperText: effectiveIntervalDays == 0
                              ? 'من 1 إلى 120 شهراً'
                              : 'من 1 إلى 120 قسط',
                          helperStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 10),
                          prefixIcon: const Icon(Icons.calendar_month_outlined, size: 20),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _customInterestPctCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: 'نسبة التقسيط (%)',
                          labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 13),
                          helperText: '0% بسعر الكاش',
                          helperStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 10),
                          prefixIcon: const Icon(Icons.percent_rounded, size: 20),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // Payment Interval Selector
              Text(
                'دورية السداد',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade700,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final option in const [
                    (0, 'شهري'),
                    (7, 'أسبوعي (7 أيام)'),
                    (10, 'كل 10 أيام'),
                    (15, 'كل 15 يوم'),
                    (-1, 'مخصص'),
                  ])
                    ChoiceChip(
                      label: Text(
                        option.$2,
                        style: const TextStyle(fontFamily: 'Cairo', fontSize: 11.5),
                      ),
                      selected: _selectedIntervalPreset == option.$1,
                      onSelected: (_) =>
                          setState(() => _selectedIntervalPreset = option.$1),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              if (_selectedIntervalPreset == -1) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _customIntervalDaysCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'عدد الأيام بين كل قسط *',
                    labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 13),
                    helperText: 'مثال: 7 للأسبوعي، 10، 14، 20 يوماً (من 1 إلى 365)',
                    helperStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 10),
                    prefixIcon: const Icon(Icons.event_repeat_rounded, size: 20),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  ),
                ),
              ],
              const SizedBox(height: 12),

              // Interest model selector
              DropdownButtonFormField<InstallmentInterestModel>(
                isExpanded: true,
                initialValue: _selectedModel,
                decoration: InputDecoration(
                  labelText: 'نظام التقسيط',
                  labelStyle: const TextStyle(fontFamily: 'Cairo'),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  prefixIcon: const Icon(Icons.percent_rounded),
                ),
                items: InstallmentInterestModel.values
                    .map((m) => DropdownMenuItem(
                          value: m,
                          child: Text(
                            _modelLabel(m, effectiveInterestPct),
                            style: const TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _selectedModel = v);
                },
              ),
              const SizedBox(height: 12),

              // Down payment
              TextField(
                key: _downPaymentKey,
                controller: _downPaymentCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'الدفعة المقدمة (بالجنيه)',
                  labelStyle: const TextStyle(fontFamily: 'Cairo'),
                  helperText: 'الحد الأقصى: ${Money(widget.totalPiasters).toDisplay()} ج.م (تُقيد بالخزينة فوراً)',
                  helperStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 11),
                  prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 14),

              // Live Financial Simulation Box
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'معاينة حساب التقسيط:',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                            color: AppColors.primary,
                          ),
                        ),
                        Text(
                          '$effectiveDuration شهور',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text('أصل الفاتورة:', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600)),
                        ),
                        Text('${Money(widget.totalPiasters).toDisplay()} ج.م', style: const TextStyle(fontFamily: 'Cairo', fontSize: 12, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text('المقدم المدفوع:', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600)),
                        ),
                        Text('${Money(downPiasters).toDisplay()} ج.م', style: const TextStyle(fontFamily: 'Cairo', fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF0284C7))),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text('المتبقي للتقسيط (أصل الدين):', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600)),
                        ),
                        Text('${Money(financedPiasters).toDisplay()} ج.م', style: const TextStyle(fontFamily: 'Cairo', fontSize: 12, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text('زيادة التقسيط:', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600)),
                        ),
                        Text(
                          totalInterestPiasters > 0
                              ? '${Money(totalInterestPiasters).toDisplay()} ج.م ($effectiveInterestPct%)'
                              : '0.00 ج.م (بسعر الكاش)',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: totalInterestPiasters > 0 ? AppColors.warning : AppColors.success,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            effectiveIntervalDays == 0
                                ? 'القسط الشهري التقديري:'
                                : 'قيمة القسط (${InstallmentCalculator.formatIntervalLabel(effectiveIntervalDays)}):',
                            style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600),
                          ),
                        ),
                        Text(
                          '${Money(monthlyAmountPiasters).toDisplay()} ج.م / ${effectiveIntervalDays == 0 ? 'شهر' : InstallmentCalculator.formatIntervalLabel(effectiveIntervalDays)}',
                          style: TextStyle(fontFamily: 'Cairo', fontSize: 13, fontWeight: FontWeight.bold, color: AppColors.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text('تاريخ أول قسط (اضغط للتعديل):', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, color: Colors.grey.shade600)),
                        ),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () async {
                            final now = DateTime.now();
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: _customFirstDueDate ?? firstDueDate,
                              firstDate: DateTime(now.year, now.month, now.day),
                              lastDate: DateTime(now.year + 5),
                            );
                            if (picked != null) {
                              setState(() => _customFirstDueDate = picked);
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.edit_calendar_rounded, size: 14, color: AppColors.secondary),
                                const SizedBox(width: 4),
                                Text(
                                  DateFormat('yyyy/MM/dd').format(_customFirstDueDate ?? firstDueDate),
                                  style: TextStyle(fontFamily: 'Cairo', fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.secondary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _waiverCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: 'خصم سماح / جبر مبلغ من الإجمالي (ج.م - اختياري)',
                        prefixIcon: const Icon(Icons.discount_outlined, size: 18),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                    if (effectiveWaiverPiasters > 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'خصم السماح / الجبر:',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12,
                              color: AppColors.secondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            '-${Money(effectiveWaiverPiasters).toDisplay()} ج.م',
                            style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                              color: AppColors.secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                    const Divider(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text('إجمالي التزام العميل:', style: TextStyle(fontFamily: 'Cairo', fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                        Text(
                          '${Money(totalObligationPiasters).toDisplay()} ج.م',
                          style: const TextStyle(fontFamily: 'Cairo', fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.onSurface),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              if (widget.pinRequired && _pinChecked && !_isPinSet) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.lock_person_rounded, color: AppColors.warning, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _isCurrentUserAdmin
                                  ? 'لم يتم تعيين كلمة سر المدير (PIN) بعد. عيّنها الآن لإتمام عملية التقسيط.'
                                  : 'لم يتم تعيين كلمة سر المدير بعد — يرجى مراجعة المدير لتعيين كلمة السر.',
                              style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: AppColors.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_isCurrentUserAdmin) ...[
                        const SizedBox(height: 10),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _openSetManagerPinDialog,
                          icon: const Icon(Icons.key_rounded, size: 16),
                          label: const Text(
                            'تعيين كلمة سر المدير الآن',
                            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else if (widget.pinRequired) ...[
                const SizedBox(height: 14),
                TextField(
                  key: _pinKey,
                  controller: _pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'الرقم السري للمدير (PIN)',
                    labelStyle: const TextStyle(fontFamily: 'Cairo'),
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text(
                  'بيانات تواصل إضافية والضامن (اختياري)',
                  style: TextStyle(fontFamily: 'Cairo', fontSize: 12.5, fontWeight: FontWeight.bold),
                ),
                children: [
                  TextField(
                    controller: _secondaryPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'رقم هاتف إضافي للعميل',
                      prefixIcon: const Icon(Icons.phone_android_rounded, size: 18),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      isDense: true,
                    ),
                  ),
                  if (_savedGuarantors.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        'اختيار من الضامنين المسجلين سابقاً:',
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: _savedGuarantors.take(8).map((g) {
                          final label = g.phone.isNotEmpty
                              ? '${g.name} (${g.phone})'
                              : g.name;
                          return ActionChip(
                            avatar: const Icon(Icons.verified_user_outlined, size: 14),
                            label: Text(
                              label,
                              style: const TextStyle(fontFamily: 'Cairo', fontSize: 11),
                            ),
                            onPressed: () {
                              setState(() {
                                _guarantorNameCtrl.text = g.name;
                                _guarantorPhoneCtrl.text = g.phone;
                              });
                            },
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: _guarantorNameCtrl,
                    decoration: InputDecoration(
                      labelText: 'اسم الضامن',
                      prefixIcon: const Icon(Icons.person_outline_rounded, size: 18),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _guarantorPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'رقم هاتف الضامن',
                      prefixIcon: const Icon(Icons.verified_user_outlined, size: 18),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
              ),
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded, color: AppColors.error, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(fontFamily: 'Cairo', color: AppColors.error, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isValidating ? null : () => Navigator.pop(context),
          child: Text('إلغاء', style: TextStyle(fontFamily: 'Cairo', color: Colors.grey.shade700)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          ),
          onPressed: (_isValidating || (widget.pinRequired && _pinChecked && !_isPinSet))
              ? null
              : _submit,
          child: _isValidating
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('تأكيد التقسيط', style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}
