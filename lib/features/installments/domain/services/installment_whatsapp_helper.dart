import '../../../../core/utils/money.dart';

/// Builds formatted WhatsApp reminder links and polite Arabic messages
/// for upcoming or overdue installment payments.
class InstallmentWhatsAppHelper {
  const InstallmentWhatsAppHelper._();

  /// Normalizes a phone number to international digits for `wa.me`.
  /// Egyptian mobile numbers starting with `01...` (11 digits) are converted to `201...`.
  /// Returns `null` if [rawPhone] has no valid digits.
  static String? formatWhatsAppPhone(String? rawPhone) {
    if (rawPhone == null) return null;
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

  static String buildReminderMessage({
    required String storeName,
    required String customerName,
    required int dueAmountPiasters,
    DateTime? dueDate,
    bool isOverdue = false,
    int? overduePiasters,
  }) {
    final safeStore = storeName.trim().isNotEmpty ? storeName.trim() : 'المتجر';
    final safeCustomer =
        customerName.trim().isNotEmpty ? customerName.trim() : 'عميلنا العزيز';
    final amountStr = Money(dueAmountPiasters).toDisplay();
    final dateStr = dueDate != null
        ? '${dueDate.year}/${dueDate.month.toString().padLeft(2, '0')}/${dueDate.day.toString().padLeft(2, '0')}'
        : null;

    if (isOverdue) {
      final overdueStr =
          Money(overduePiasters ?? dueAmountPiasters).toDisplay();
      final datePart = dateStr != null ? ' (تاريخ الاستحقاق: $dateStr)' : '';
      return 'السلام عليكم أ/ $safeCustomer،\n'
          'نذكّركم بلطف من *$safeStore* بوجود قسط متأخر بمبلغ *$overdueStr ج.م*$datePart.\n'
          'نسعد بتواصلكم أو سداد القسط في أقرب وقت ممكن. شكراً لتعاونكم.';
    }

    final datePart = dateStr != null ? ' بتاريخ *$dateStr*' : '';
    return 'السلام عليكم أ/ $safeCustomer،\n'
        'تذكير ودي من *$safeStore* بموعد استحقاق القسط القادم بقيمة *$amountStr ج.م*$datePart.\n'
        'شكراً لالتزامكم وثقتكم بنا.';
  }

  static Uri? buildWhatsAppUri({
    required String? phone,
    required String storeName,
    required String customerName,
    required int dueAmountPiasters,
    DateTime? dueDate,
    bool isOverdue = false,
    int? overduePiasters,
  }) {
    final formattedPhone = formatWhatsAppPhone(phone);
    if (formattedPhone == null || formattedPhone.isEmpty) return null;

    final message = buildReminderMessage(
      storeName: storeName,
      customerName: customerName,
      dueAmountPiasters: dueAmountPiasters,
      dueDate: dueDate,
      isOverdue: isOverdue,
      overduePiasters: overduePiasters,
    );
    return Uri.parse(
      'https://wa.me/$formattedPhone?text=${Uri.encodeComponent(message)}',
    );
  }
}

