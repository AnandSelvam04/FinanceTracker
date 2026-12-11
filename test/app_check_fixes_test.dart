import 'dart:convert';

import 'package:finance_tracker/providers/settings_provider.dart';
import 'package:finance_tracker/services/email_alerts.dart';
import 'package:finance_tracker/services/sms_import.dart';
import 'package:finance_tracker/services/sms_service.dart';
import 'package:finance_tracker/utils/db_constants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fixes from a whole-app check: alert wordings read the wrong way, and
/// settings a backup left behind.
void main() {
  final at = DateTime(2026, 12, 8, 15);
  ParsedSms? parse(String body, {String sender = 'VM-ICICIB'}) =>
      SmsImport.parse(sender: sender, body: body, receivedAt: at);

  group('alert wording', () {
    test('a card spend that quotes the available credit limit is spending', () {
      final p = parse('Your ICICI Bank Credit Card XX6003 has been used for a '
          'transaction of INR 2,350.00 on Dec 08, 2026. Info: ZOMATO. The '
          'Available Credit Limit on your card is INR 1,23,456.78.')!;
      expect(p.type, DbConstants.txExpense);
      expect(p.amount, 235000);
      expect(p.last4, '6003');
    });

    test('"Avl Cr Lmt" is not money arriving either', () {
      final p = parse('INR 499.00 used for a txn on Card XX6003 at SWIGGY. '
          'Avl Cr Lmt INR 50,000.00')!;
      expect(p.type, DbConstants.txExpense);
    });

    test('"Thank you for using your card for Rs…" is spending', () {
      final p = parse(
          'Thank you for using your SBI Credit Card ending 4455 for Rs. '
          '1,250.00 at AMAZON on 08/12/26.',
          sender: 'VM-SBICRD')!;
      expect(p.type, DbConstants.txExpense);
      expect(p.amount, 125000);
      expect(p.last4, '4455');
      expect(p.description, 'AMAZON');
    });

    test('setting up a UPI autopay mandate is not a payment', () {
      expect(
          parse('UPI mandate of Rs.199 has been successfully created for '
              'NETFLIX. Debit will be on 10-12-26.'),
          isNull);
      expect(
          parse('AutoPay set up for SPOTIFY of Rs.119 monthly on your HDFC '
              'Bank Card 5678.'),
          isNull);
    });

    test('the debit a mandate makes is still read', () {
      final p = parse('Rs.199.00 debited from A/c XX4821 for UPI Mandate '
          'NETFLIX on 10-12-26.')!;
      expect(p.type, DbConstants.txExpense);
      expect(p.amount, 19900);
    });

    test('a credit limit increase is still ignored', () {
      expect(
          parse('Congratulations! Your credit limit on ICICI Bank Credit Card '
              'XX6003 has been increased to Rs.3,00,000.'),
          isNull);
    });

    test('the same fixes hold for an email', () {
      final text = EmailAlerts.plainText('<table><tr><td>Dear Customer,</td>'
          '</tr><tr><td>Your ICICI Bank Credit Card XX6003 has been used for a '
          'transaction of INR 2,350.00 on Dec 08, 2026. Info: ZOMATO.</td></tr>'
          '<tr><td>The Available Credit Limit on your card is INR 1,23,456.78.'
          '</td></tr></table><p>Never share your OTP.</p>');
      final alert = EmailAlerts.alertText(text, sender: 'ICICIBANK-EMAIL')!;
      expect(
          parse(alert, sender: 'ICICIBANK-EMAIL')!.type, DbConstants.txExpense);
    });
  });

  group('backups', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('carry budget rollover and the SMS merchant lists', () async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setBudgetRollover(true);
      await SmsService.ignoreMerchant('PAYTM WALLET');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(SmsService.investmentMerchantsKey,
          '{"zerodha":{"type":"Stocks","name":"Zerodha"}}');

      // Through JSON, as a backup file stores it.
      final exported =
          jsonDecode(jsonEncode(await SettingsProvider.exportForBackup()))
              as Map<String, dynamic>;

      SharedPreferences.setMockInitialValues({});
      await SettingsProvider.importFromBackup(exported);
      final restored = SettingsProvider();
      await restored.load();
      expect(restored.budgetRollover, isTrue);
      expect(await SmsService.ignoredMerchants(), isNotEmpty);
      expect(
          (await SmsService.investmentMerchants())['zerodha']?.type, 'Stocks');
    });

    test('a list holding anything but text is skipped on restore', () async {
      await SettingsProvider.importFromBackup({
        SmsService.ignoredMerchantsKey: [1, 2],
      });
      expect(await SmsService.ignoredMerchants(), isEmpty);
    });
  });
}
