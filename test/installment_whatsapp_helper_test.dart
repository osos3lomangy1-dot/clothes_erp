import 'package:clothes_erp/features/installments/domain/services/installment_whatsapp_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('InstallmentWhatsAppHelper Tests', () {
    test('formatWhatsAppPhone converts Egyptian 01x numbers to 201x', () {
      expect(
        InstallmentWhatsAppHelper.formatWhatsAppPhone('01012345678'),
        '201012345678',
      );
      expect(
        InstallmentWhatsAppHelper.formatWhatsAppPhone('011-2345-6789'),
        '201123456789',
      );
      expect(
        InstallmentWhatsAppHelper.formatWhatsAppPhone('+20 120 000 1111'),
        '201200001111',
      );
      expect(
        InstallmentWhatsAppHelper.formatWhatsAppPhone('00201555556666'),
        '201555556666',
      );
      expect(InstallmentWhatsAppHelper.formatWhatsAppPhone(''), isNull);
      expect(InstallmentWhatsAppHelper.formatWhatsAppPhone(null), isNull);
    });

    test('buildWhatsAppUri builds encoded Arabic reminder link for upcoming and overdue installments', () {
      final upcomingUri = InstallmentWhatsAppHelper.buildWhatsAppUri(
        phone: '01098765432',
        storeName: 'متجر الأناقة',
        customerName: 'أحمد علي',
        dueAmountPiasters: 50000,
        dueDate: DateTime(2026, 12, 5),
        isOverdue: false,
      );

      expect(upcomingUri, isNotNull);
      expect(upcomingUri!.host, 'wa.me');
      expect(upcomingUri.path, '/201098765432');
      final decodedUpcoming = upcomingUri.queryParameters['text'] ?? '';
      expect(decodedUpcoming, contains('متجر الأناقة'));
      expect(decodedUpcoming, contains('أحمد علي'));
      expect(decodedUpcoming, contains('500.00 ج.م'));
      expect(decodedUpcoming, contains('2026/12/05'));

      final overdueUri = InstallmentWhatsAppHelper.buildWhatsAppUri(
        phone: '01234567890',
        storeName: 'متجر الأناقة',
        customerName: 'محمود حسن',
        dueAmountPiasters: 30000,
        dueDate: DateTime(2026, 11, 20),
        isOverdue: true,
        overduePiasters: 60000,
      );

      expect(overdueUri, isNotNull);
      expect(overdueUri!.path, '/201234567890');
      final decodedOverdue = overdueUri.queryParameters['text'] ?? '';
      expect(decodedOverdue, contains('متأخر'));
      expect(decodedOverdue, contains('600.00 ج.م'));

      expect(
        InstallmentWhatsAppHelper.buildWhatsAppUri(
          phone: null,
          storeName: 'متجر الأناقة',
          customerName: 'عميل',
          dueAmountPiasters: 10000,
        ),
        isNull,
      );
    });
  });
}

