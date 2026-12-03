import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/core/errors/failures.dart';
import 'package:clothes_erp/core/layout/command_palette_dialog.dart';
import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/core/utils/arabic_text_helper.dart';
import 'package:clothes_erp/features/installments/domain/entities/customer_installment_entity.dart';
import 'package:clothes_erp/features/installments/domain/facades/installments_facade.dart';
import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeInstallmentsFacade implements InstallmentsFacade {
  final List<CustomerInstallmentEntity> contracts;
  _FakeInstallmentsFacade(this.contracts);

  @override
  Future<Either<Failure, List<CustomerInstallmentEntity>>> listContracts({
    String? customerId,
    String? status,
    DateTime? fromDate,
    DateTime? toDate,
  }) async =>
      Right(contracts);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

    test('matchesFlexibleTokens strips ال prefix and matches multi-word tokens in any order', () {
      expect(
        ArabicTextHelper.matchesFlexibleTokens('إدارة عقود الأقساط', 'اقساط'),
        isTrue,
      );
      expect(
        ArabicTextHelper.matchesFlexibleTokens('الخزينة والشركاء', 'شركاء'),
        isTrue,
      );
      expect(
        ArabicTextHelper.matchesFlexibleTokens(
          'سلوك التقسيط التلقائي: خصم السماح والفكة',
          'سماح تقسيط',
        ),
        isTrue,
      );
      expect(
        ArabicTextHelper.matchesFlexibleTokens('سلوك التقسيط التلقائي', 'سماح مخزون'),
        isFalse,
      );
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

  group('CommandPaletteDialog Arabic & Installments Search', () {
    tearDown(() async => getIt.reset());

    testWidgets('matches normalized Arabic item titles and installment contracts from InstallmentsFacade', (tester) async {
      await getIt.reset();
      getIt.registerSingleton<InstallmentsFacade>(
        _FakeInstallmentsFacade([
          CustomerInstallmentEntity(
            id: 'inst_cmd_01',
            branchId: 'b1',
            saleId: 's_cmd_01',
            customerId: 'cust_cmd_01',
            totalPiasters: 50000,
            downPaymentPiasters: 10000,
            principalPiasters: 40000,
            interestBp: 0,
            monthlyAmountPiasters: 10000,
            remainingPiasters: 30000,
            durationMonths: 4,
            startDate: DateTime(2026, 1, 1),
            endDate: DateTime(2026, 5, 1),
            status: 'active',
            createdBy: 'u1',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
            guarantorName: 'إبراهيم الضامن',
            guarantorPhone: '01199887766',
            productDescription: 'ثلاجة توشيبا',
          ),
        ]),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: CommandPaletteDialog(
                items: [
                  CommandPaletteItem(
                    id: 'screen_pos',
                    title: 'نقطة البيع — أحمد',
                    category: 'الشاشات',
                    icon: Icons.point_of_sale,
                    onSelect: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Normalized Arabic search ('احمد' matches 'أحمد')
      await tester.enterText(
        find.byKey(const Key('command_palette_search_field')),
        'احمد',
      );
      await tester.pumpAndSettle();
      expect(find.text('نقطة البيع — أحمد'), findsOneWidget);

      // Installment contract search by guarantor without hamza ('ابراهيم')
      await tester.enterText(
        find.byKey(const Key('command_palette_search_field')),
        'ابراهيم',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('عقد تقسيط'), findsOneWidget);

      // Installment contract search by productDescription ('ثلاجة توشيبا')
      await tester.enterText(
        find.byKey(const Key('command_palette_search_field')),
        'ثلاجة توشيبا',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('عقد تقسيط'), findsOneWidget);
    });

    testWidgets('CommandPaletteDialog matches keywords and prioritizes title match over keyword-only match', (tester) async {
      await getIt.reset();
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: CommandPaletteDialog(
                items: [
                  CommandPaletteItem(
                    id: 'kw_only',
                    title: 'إدارة الخزينة',
                    category: 'شاشات النظام',
                    icon: Icons.account_balance_wallet_rounded,
                    keywords: const ['اقساط', 'تقسيط', 'تحصيل'],
                    onSelect: () {},
                  ),
                  CommandPaletteItem(
                    id: 'title_match',
                    title: 'إدارة عقود الأقساط',
                    category: 'شاشات النظام',
                    icon: Icons.payments_rounded,
                    keywords: const ['تقسيط'],
                    onSelect: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('command_palette_search_field')),
        'اقساط',
      );
      await tester.pumpAndSettle();

      expect(find.text('إدارة الخزينة'), findsOneWidget);
      expect(find.text('إدارة عقود الأقساط'), findsOneWidget);

      // Title match ('إدارة عقود الأقساط') must appear above keyword-only match ('إدارة الخزينة')
      final titleY = tester.getTopLeft(find.text('إدارة عقود الأقساط')).dy;
      final kwY = tester.getTopLeft(find.text('إدارة الخزينة')).dy;
      expect(titleY, lessThan(kwY));
    });
  });
}

