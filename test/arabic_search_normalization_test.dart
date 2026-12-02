import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/core/utils/arabic_text_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ArabicTextHelper.containsNormalized', () {
    test('normalizes Alef variations (أ/إ/آ -> ا)', () {
      expect(ArabicTextHelper.containsNormalized('أحمد محمود', 'احمد'), isTrue);
      expect(ArabicTextHelper.containsNormalized('إبراهيم علي', 'ابراهيم'), isTrue);
      expect(ArabicTextHelper.containsNormalized('آمال حسن', 'امال'), isTrue);
    });

    test('normalizes Yaa (ى/ي) and Taa Marbuta (ة/ه)', () {
      expect(ArabicTextHelper.containsNormalized('مصطفى كامل', 'مصطفي'), isTrue);
      expect(ArabicTextHelper.containsNormalized('سارة محمد', 'ساره'), isTrue);
      expect(ArabicTextHelper.containsNormalized('مدرسة النور', 'مدرسه'), isTrue);
    });

    test('matches compound names with or without spaces (عبدالرحمن / عبد الرحمن)', () {
      expect(ArabicTextHelper.containsNormalized('عبدالرحمن خالد', 'عبد الرحمن'), isTrue);
      expect(ArabicTextHelper.containsNormalized('عبد الرحمن خالد', 'عبدالرحمن'), isTrue);
    });
  });

  group('AppUpdateService silent script generation', () {
    test('installer launch script uses ping (no timeout /t) and silent Inno flags', () {
      final script = AppUpdateService.buildInstallerLaunchScript(
        r'C:\Users\Test\Downloads\bay3ah_setup_1.0.20.exe',
      );
      expect(script, isNot(contains('timeout /t')));
      expect(script, contains('ping -n 2 127.0.0.1 >nul'));
      expect(
        script,
        contains('/SILENT /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS'),
      );
    });

    test('portable update script uses ping instead of timeout /t', () {
      final script = AppUpdateService.buildPortableUpdateScript(
        r'C:\Temp\bay3ah_new.exe',
        r'C:\App\bay3ah.exe',
      );
      expect(script, isNot(contains('timeout /t')));
      expect(script, contains('ping -n 3 127.0.0.1 >nul'));
      expect(script, contains('ping -n 2 127.0.0.1 >nul'));
    });
  });
}

