import 'package:finance_tracker/services/email_alerts.dart';
import 'package:finance_tracker/services/sms_import.dart';
import 'package:finance_tracker/utils/db_constants.dart';
import 'package:flutter_test/flutter_test.dart';

/// Bank alert emails that put the transaction and the safety footer ("never
/// share your OTP", "click here") in one paragraph. Read line by line, the
/// footer made the parser turn the whole email down, so these were never
/// offered for import.
void main() {
  ({int amount, String? last4, String description, String type})? read(
      String html) {
    final text = EmailAlerts.plainText(html);
    final alert = EmailAlerts.alertText(text, sender: 'BANK-EMAIL');
    if (alert == null) return null;
    final p = SmsImport.parse(
        sender: 'BANK-EMAIL', body: alert, receivedAt: DateTime(2026, 12, 8));
    if (p == null) return null;
    expect(alert.toLowerCase(), isNot(contains('otp')));
    return (
      amount: p.amount,
      last4: p.last4,
      description: p.description,
      type: p.type
    );
  }

  test('a card alert with the OTP warning in the same paragraph', () {
    final r = read('<p>Dear Card Member,</p><p>Thank you for using your HDFC '
        'Bank Credit Card ending 1234 for Rs 1,250.00 at AMAZON on '
        '08-12-2026 10:15:22. Authorization code:- 123456. If you have not '
        'done this transaction, please call 18002586161. Never share your '
        'OTP, CVV or password with anyone.</p>');
    expect(r, isNotNull);
    expect(r!.amount, 125000);
    expect(r.last4, '1234');
    expect(r.description, 'AMAZON');
    expect(r.type, DbConstants.txExpense);
  });

  test('a card alert ending in "click here" and an OTP warning', () {
    final r = read('<div>Dear Customer, Your ICICI Bank Credit Card XX1234 '
        'has been used for a transaction of INR 500.00 on Dec 08, 2026 at '
        '10:15:22. Info: SWIGGY. The Available Credit Limit on your card is '
        'INR 1,00,000.00. In case you have not done this transaction, please '
        'click here to block your card. Never share your OTP.</div>');
    expect(r, isNotNull);
    expect(r!.amount, 50000);
    expect(r.last4, '1234');
    expect(r.type, DbConstants.txExpense);
  });

  test('an account debit with the footer in one paragraph', () {
    final r = read('<p>Dear Customer, Your A/C XXXXX1234 has been debited by '
        'Rs.500.00 on 08Dec26 transfer to SWIGGY. Avl Bal Rs 10,000.00. If '
        'not done by you, call 1800111109. Do not share your OTP or password '
        'with anyone. -SBI</p>');
    expect(r, isNotNull);
    expect(r!.amount, 50000);
    expect(r.last4, '1234');
    expect(r.type, DbConstants.txExpense);
  });

  test('words joined by non-breaking spaces', () {
    final r = read('<p>Dear&nbsp;Customer,</p><p>Rs.&nbsp;500.00&nbsp;is&nbsp;'
        'debited&nbsp;from&nbsp;your&nbsp;Kotak&nbsp;Bank&nbsp;A/c&nbsp;XX1234'
        '&nbsp;to&nbsp;swiggy@ybl&nbsp;on&nbsp;08-12-26.&nbsp;Not&nbsp;you?'
        '&nbsp;Click here to report.</p>');
    expect(r, isNotNull);
    expect(r!.amount, 50000);
    expect(r.last4, '1234');
  });

  test('an alert on lines of its own is still read as before', () {
    final r = read('<td>Dear Customer,<br><br>Rs.499.00 has been debited '
        'from account **1234 to VPA swiggy@ybl SWIGGY on 08-12-26. Your UPI '
        'transaction reference number is 634512345678.<br><br>If you did not '
        'authorize this transaction, please report it immediately by calling '
        '18002586161.<br><br>Warm Regards,<br>HDFC Bank</td>');
    expect(r, isNotNull);
    expect(r!.amount, 49900);
    expect(r.description, 'SWIGGY');
  });

  test('a paragraph that only warns about OTPs is still not a transaction', () {
    expect(
        read('<p>Dear Customer, never share your OTP with anyone. Rs.0 is '
            'all it takes for fraudsters. Click here to learn more.</p>'),
        isNull);
    expect(
        read('<p>Your OTP for the transaction of Rs.500.00 at AMAZON is '
            '123456. Do not share it with anyone.</p>'),
        isNull);
  });
}
