import '../../../../core/utils/money.dart';

class WhatsAppRecipientOption {
  final String label;
  final String role;
  final String phone;
  final bool isGuarantor;
  final String? guarantorName;

  const WhatsAppRecipientOption({
    required this.label,
    required this.role,
    required this.phone,
    this.isGuarantor = false,
    this.guarantorName,
  });
}

/// Builds formatted WhatsApp reminder links and polite Arabic messages
/// for upcoming or overdue installment payments (customer & guarantor).
class InstallmentWhatsAppHelper {
  const InstallmentWhatsAppHelper._();

  /// Normalizes a phone number to international digits for `wa.me`.
  /// Egyptian mobile numbers starting with `01...` (11 digits) are converted to `201...`.
  /// Returns `null` if [rawPhone] has no valid digits.
  static String? formatWhatsAppPhone(String? rawPhone) {
    if (rawPhone == null) return null;
    if (rawPhone.trim().startsWith('__NO_PHONE__')) return null;
    var digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;

    if (digits.startsWith('00')) {
      digits = digits.substring(2);
    }
    if (digits.startsWith('01') && digits.length == 11) {
      return '2$digits';
    }
    if (digits.startsWith('0') && digits.length >= 10) {
      return '20${digits.substring(1)}';
    }
    return digits;
  }

  /// Collects all valid unique phone recipients (primary, secondary, guarantor).
  static List<WhatsAppRecipientOption> collectRecipients({
    String? primaryPhone,
    String? secondaryPhone,
    String? guarantorName,
    String? guarantorPhone,
  }) {
    final list = <WhatsAppRecipientOption>[];
    final seenPhones = <String>{};

    void addIfValid({
      required String? rawPhone,
      required String label,
      required String role,
      bool isGuarantor = false,
      String? gName,
    }) {
      final norm = formatWhatsAppPhone(rawPhone);
      if (norm == null || norm.isEmpty || seenPhones.contains(norm)) return;
      seenPhones.add(norm);
      list.add(
        WhatsAppRecipientOption(
          label: label,
          role: role,
          phone: rawPhone!.trim(),
          isGuarantor: isGuarantor,
          guarantorName: gName,
        ),
      );
    }

    addIfValid(
      rawPhone: primaryPhone,
      label: 'العميل (الرقم الأساسي)',
      role: 'العميل',
    );
    addIfValid(
      rawPhone: secondaryPhone,
      label: 'العميل (رقم إضافي)',
      role: 'العميل',
    );
    addIfValid(
      rawPhone: guarantorPhone,
      label: (guarantorName != null && guarantorName.trim().isNotEmpty)
          ? 'الضامن: ${guarantorName.trim()}'
          : 'الضامن',
      role: 'الضامن',
      isGuarantor: true,
      gName: guarantorName,
    );

    return list;
  }

  /// Returns `true` when [dueDate] is today or within [withinDays] days ahead (0..withinDays).
  static bool isDueSoon(
    DateTime dueDate, {
    DateTime? now,
    int withinDays = 2,
  }) {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final target = DateTime(dueDate.year, dueDate.month, dueDate.day);
    final diffDays = target.difference(today).inDays;
    return diffDays >= 0 && diffDays <= withinDays;
  }

  static String buildUpcomingReminderMessage({
    required String storeName,
    required String customerName,
    required int dueAmountPiasters,
    DateTime? dueDate,
    bool isGuarantor = false,
    String? guarantorName,
    int? totalContractObligationPiasters,
  }) {
    return buildReminderMessage(
      storeName: storeName,
      customerName: customerName,
      dueAmountPiasters: dueAmountPiasters,
      dueDate: dueDate,
      isOverdue: false,
      isUpcomingSoon: true,
      isGuarantor: isGuarantor,
      guarantorName: guarantorName,
      totalContractObligationPiasters: totalContractObligationPiasters,
    );
  }

  static String buildReminderMessage({
    required String storeName,
    required String customerName,
    required int dueAmountPiasters,
    DateTime? dueDate,
    bool isOverdue = false,
    bool isUpcomingSoon = false,
    int? overduePiasters,
    bool isGuarantor = false,
    String? guarantorName,
    int? totalContractObligationPiasters,
  }) {
    final safeStore = storeName.trim().isNotEmpty ? storeName.trim() : 'المتجر';
    final safeCustomer =
        customerName.trim().isNotEmpty ? customerName.trim() : 'عميلنا العزيز';
    final amountStr = Money(dueAmountPiasters).toDisplay();
    final dateStr = dueDate != null
        ? '${dueDate.year}/${dueDate.month.toString().padLeft(2, '0')}/${dueDate.day.toString().padLeft(2, '0')}'
        : null;
    final totalLine = totalContractObligationPiasters != null
        ? '\nالإجمالي بالتقسيط: *${Money(totalContractObligationPiasters).toDisplay()} ج.م*'
        : '';

    if (isGuarantor) {
      final safeGuarantor =
          (guarantorName != null && guarantorName.trim().isNotEmpty)
              ? guarantorName.trim()
              : 'الكريم';
      final effectiveAmountStr = isOverdue
          ? Money(overduePiasters ?? dueAmountPiasters).toDisplay()
          : amountStr;
      final statusWord = isOverdue ? 'متأخر' : 'مستحق';
      final datePart = dateStr != null ? ' بتاريخ *$dateStr*' : '';
      return 'السلام عليكم أ/ $safeGuarantor،\n'
          'نتواصل معكم من *$safeStore* بصفتكم الضامن للعميل أ/ *$safeCustomer*.\n'
          'نود تذكيركم بلطف بوجود قسط $statusWord بقيمة *$effectiveAmountStr ج.م*$datePart على عقد العميل.$totalLine\n'
          'نرجو التكرم بالمتابعة والتنسيق للسداد. شكراً جزيلاً لتعاونكم.';
    }

    if (isOverdue) {
      final overdueStr =
          Money(overduePiasters ?? dueAmountPiasters).toDisplay();
      final datePart = dateStr != null ? ' (تاريخ الاستحقاق: $dateStr)' : '';
      return 'السلام عليكم أ/ $safeCustomer،\n'
          'نذكّركم بلطف من *$safeStore* بوجود قسط متأخر بمبلغ *$overdueStr ج.م*$datePart.$totalLine\n'
          'نسعد بتواصلكم أو سداد القسط في أقرب وقت ممكن. شكراً لتعاونكم.';
    }

    if (isUpcomingSoon) {
      final datePart = dateStr != null ? ' يوم *$dateStr*' : '';
      return 'السلام عليكم أ/ $safeCustomer،\n'
          'تذكير لطيف من *$safeStore* بموعد قسطك القادم$datePart بمبلغ *$amountStr ج.م*.$totalLine\n'
          'نشكرك على التزامك وثقتك بنا.';
    }

    final datePart = dateStr != null ? ' بتاريخ *$dateStr*' : '';
    return 'السلام عليكم أ/ $safeCustomer،\n'
        'تذكير ودي من *$safeStore* بموعد استحقاق القسط القادم بقيمة *$amountStr ج.م*$datePart.$totalLine\n'
        'شكراً لالتزامكم وثقتكم بنا.';
  }

  static Uri? buildWhatsAppUri({
    required String? phone,
    required String storeName,
    required String customerName,
    required int dueAmountPiasters,
    DateTime? dueDate,
    bool isOverdue = false,
    bool isUpcomingSoon = false,
    int? overduePiasters,
    bool isGuarantor = false,
    String? guarantorName,
    int? totalContractObligationPiasters,
  }) {
    final formattedPhone = formatWhatsAppPhone(phone);
    if (formattedPhone == null || formattedPhone.isEmpty) return null;

    final message = buildReminderMessage(
      storeName: storeName,
      customerName: customerName,
      dueAmountPiasters: dueAmountPiasters,
      dueDate: dueDate,
      isOverdue: isOverdue,
      isUpcomingSoon: isUpcomingSoon,
      overduePiasters: overduePiasters,
      isGuarantor: isGuarantor,
      guarantorName: guarantorName,
      totalContractObligationPiasters: totalContractObligationPiasters,
    );
    return Uri.parse(
      'https://wa.me/$formattedPhone?text=${Uri.encodeComponent(message)}',
    );
  }

  /// Builds a formatted WhatsApp receipt message after recording an installment payment.
  static String buildPaymentReceiptMessage({
    required String customerName,
    required int paidAmountPiasters,
    required int remainingAfterPiasters,
    DateTime? nextDueDate,
    String? storeName,
  }) {
    final safeStore =
        (storeName != null && storeName.trim().isNotEmpty)
            ? storeName.trim()
            : 'المتجر';
    final safeCustomer =
        customerName.trim().isNotEmpty ? customerName.trim() : 'عميلنا العزيز';
    final paidStr = Money(paidAmountPiasters).toDisplay();
    final remStr =
        Money(remainingAfterPiasters < 0 ? 0 : remainingAfterPiasters).toDisplay();
    final nextLine = nextDueDate != null
        ? '\nموعد القسط القادم: *${nextDueDate.year}/${nextDueDate.month.toString().padLeft(2, '0')}/${nextDueDate.day.toString().padLeft(2, '0')}*'
        : '';
    return 'السلام عليكم أ/ $safeCustomer،\n'
        'إيصال سداد قسط من *$safeStore*:\n'
        'المبلغ المدفوع: *$paidStr ج.م*\n'
        'المتبقي الحالي: *$remStr ج.م*$nextLine\n'
        'شكراً لالتزامكم وثقتكم بنا.';
  }

  /// Builds a `https://wa.me/...` URI for sending a payment receipt via WhatsApp.
  /// Returns `null` if [phone] is missing or invalid.
  static Uri? buildPaymentReceiptWhatsAppUri({
    required String? phone,
    required String customerName,
    required int paidAmountPiasters,
    required int remainingAfterPiasters,
    DateTime? nextDueDate,
    String? storeName,
  }) {
    final formattedPhone = formatWhatsAppPhone(phone);
    if (formattedPhone == null || formattedPhone.isEmpty) return null;
    final message = buildPaymentReceiptMessage(
      customerName: customerName,
      paidAmountPiasters: paidAmountPiasters,
      remainingAfterPiasters: remainingAfterPiasters,
      nextDueDate: nextDueDate,
      storeName: storeName,
    );
    return Uri.parse(
      'https://wa.me/$formattedPhone?text=${Uri.encodeComponent(message)}',
    );
  }
}

