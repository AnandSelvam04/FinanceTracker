import 'dart:convert';

import 'package:finance_tracker/models/expense.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/services/email_alerts.dart';
import 'package:finance_tracker/services/gmail_service.dart';
import 'package:finance_tracker/services/sms_import.dart';
import 'package:finance_tracker/services/sms_service.dart';
import 'package:finance_tracker/utils/db_constants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Two alert emails in the wording of real ones that were missing from
/// Import from Gmail: an ICICI credit card UPI spend and an HDFC UPI debit,
/// each with the bank's long safety footer. Card, account, reference and
/// payee details are made up.
const _icici = '''Dear Customer,

Your ICICI Bank Credit Card XX4417 has been used for a transaction of INR 50.00 on Dec 13, 2026 at 05:21:49. Info: UPI-600000000001-RAVI STORES.

The Available Credit Limit on your card is INR 2,45,310.00 and Total Credit Limit is INR 2,50,000.00. The above limits are a total of the limits of all the Credit Cards issued to the primary card holder, including any supplementary cards.


In case you have not done this transaction, to report it please call on 18002662 or SMS BLOCK space 4417 to 9215676766 from your registered mobile number and if you are outside India, call on 04071403333.

In case you require any further information, you may call our Customer Care or write to us at customer.care@icicibank.com

Contact your RM @ Express Relationship Banking 022-44400000.


Never share your OTP, URN, CVV or passwords with anyone even if the person claims to be a bank employee.

Sincerely,

Team ICICI Bank''';

const _hdfc = '''Dear Customer,

Greetings from HDFC Bank!

Rs.30.00 is debited from your account ending 5582 towards VPA *********ab1c@ptys (LAKSHMI GENERAL STORES) on 13-12-26.

UPI transaction reference no.: 600000000002.

If you did not authorize this transaction, please report it immediately at:
a. When in India (Toll free): 1800 258 6161
b. When abroad: 9122 61606160
c. Or SMS 'BLOCK UPI' to 7308080808.

We're here to support you in every step of the way.

Warm regards,
HDFC Bank''';

/// Scapia's card email, which gives the merchant as a labelled field, laid
/// out as its table. The card digits are made up.
const _scapiaHtml = '<html><body><table>'
    '<tr><td><h2>Your transaction was successful!</h2></td></tr>'
    "<tr><td>You've earned 39 rewards for your transaction on 13-12-2026 at "
    '01:38 PM using your Scapia Federal Visa Credit Card ending in 3321.'
    '</td></tr>'
    '<tr><td>Amount</td><td>&#8377;392.00</td></tr>'
    '<tr><td>Merchant</td><td>Flipkart</td></tr>'
    '</table></body></html>';

const _scapiaText = """Your transaction was successful!

You've earned 39 rewards for your transaction on 13-12-2026 at 01:38 PM using your Scapia Federal Visa Credit Card ending in 3321.

Amount
₹392.00

Merchant
Flipkart""";

const _scapiaFrom = 'Scapia <alerts@scapia.cards>';

/// Federal Bank's SMS for the same purchase, which names no card digits.
RawSms _scapiaSms() => RawSms(
    sender: 'JD-FEDSCP-S',
    body: 'Your txn of ₹392.00 at Flipkart on your Scapia Federal Visa credit '
        'card was successful. Not you? Go to Scapia support on the app.'
        '- Federal Bank',
    receivedAt: DateTime(2026, 12, 13, 13, 38));

/// [text] as the HTML a bank sends: one paragraph per block, lines broken
/// with <br>.
String _asHtml(String text) => '<html><body><table><tr><td>'
    '${text.split(RegExp(r'\n\s*\n')).map((p) => '<p>${p.replaceAll('\n', '<br>')}</p>').join()}'
    '</td></tr></table></body></html>';

gmail.Message _message(String id, String from, String html) => gmail.Message(
      id: id,
      internalDate: '${DateTime(2026, 12, 13, 13).millisecondsSinceEpoch}',
      payload: gmail.MessagePart(
        mimeType: 'text/html',
        headers: [gmail.MessagePartHeader(name: 'From', value: from)],
        body: gmail.MessagePartBody(data: base64Url.encode(utf8.encode(html))),
      ),
    );

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;
  DBService.dbNameOverride = 'bank_email_formats_test.db';

  group('reading the alert', () {
    for (final html in [false, true]) {
      final how = html ? 'as HTML' : 'as plain text';

      test('ICICI credit card UPI spend, $how', () {
        final text = html ? EmailAlerts.plainText(_asHtml(_icici)) : _icici;
        final alert = EmailAlerts.alertText(text, sender: 'ICICIBANK-EMAIL');
        expect(alert, isNotNull);
        final p = SmsImport.parse(
            sender: 'ICICIBANK-EMAIL',
            body: alert!,
            receivedAt: DateTime(2026, 12, 13, 13))!;
        expect(p.type, DbConstants.txExpense);
        expect(p.amount, 5000);
        expect(p.last4, '4417');
        expect(p.description, 'RAVI STORES');
        expect(p.paymentMode, 'UPI');
        expect(p.date.day, 13);
      });

      test('HDFC UPI debit, $how', () {
        final text = html ? EmailAlerts.plainText(_asHtml(_hdfc)) : _hdfc;
        final alert = EmailAlerts.alertText(text, sender: 'HDFCBANK-EMAIL');
        expect(alert, isNotNull);
        final p = SmsImport.parse(
            sender: 'HDFCBANK-EMAIL',
            body: alert!,
            receivedAt: DateTime(2026, 12, 13, 13))!;
        expect(p.type, DbConstants.txExpense);
        expect(p.amount, 3000);
        expect(p.last4, '5582');
        expect(p.description, 'LAKSHMI GENERAL STORES');
        expect(p.paymentMode, 'UPI');
      });
    }

    test('Scapia card spend names the merchant field', () {
      for (final text in [_scapiaText, EmailAlerts.plainText(_scapiaHtml)]) {
        final alert = EmailAlerts.alertText(text, sender: 'SCAPIA-EMAIL');
        expect(alert, isNotNull);
        final p = SmsImport.parse(
            sender: 'SCAPIA-EMAIL',
            body: alert!,
            receivedAt: DateTime(2026, 12, 13, 13, 39))!;
        expect(p.type, DbConstants.txExpense);
        expect(p.amount, 39200);
        expect(p.last4, '3321');
        expect(p.description, 'Flipkart');
      }
    });

    test('a merchant field stops at the next label', () {
      final p = SmsImport.parse(
          sender: 'SCAPIA-EMAIL',
          body: 'Your transaction was successful! Amount ₹120.00 Merchant '
              'Blue Tokai Coffee Date 13-12-2026 Card ending in 3321',
          receivedAt: DateTime(2026, 12, 13))!;
      expect(p.description, 'Blue Tokai Coffee');
    });

    test('the card limit footer alone is not money arriving', () {
      expect(
          SmsImport.parse(
                  sender: 'ICICIBANK-EMAIL',
                  body: 'The Available Credit Limit on your card is INR '
                      '2,45,310.00 and Total Credit Limit is INR 2,50,000.00. '
                      'The above limits are a total of the limits of all the '
                      'Credit Cards issued to the primary card holder, including '
                      'any supplementary cards.',
                  receivedAt: DateTime(2026, 12, 13))
              ?.type,
          isNot(DbConstants.txIncome));
    });

    test('both come out of a Gmail message', () {
      final icici = GmailService.toRaw(_message(
          'i1', 'ICICI Bank <credit_cards@icicibank.com>', _asHtml(_icici)))!;
      expect(icici.sender, 'ICICIBANK-EMAIL');
      expect(icici.body, contains('INR 50.00'));
      final hdfc = GmailService.toRaw(_message('h1',
          'HDFC Bank InstaAlerts <alerts@hdfcbank.net>', _asHtml(_hdfc)))!;
      expect(hdfc.sender, 'HDFCBANK-EMAIL');
      expect(hdfc.body, contains('Rs.30.00'));
    });
  });

  group('the Gmail queue', () {
    final now = DateTime(2026, 12, 13, 18);
    RawSms mail(String id, String from, String text) =>
        GmailService.toRaw(_message(id, from, _asHtml(text)))!;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await DBService().clearAll();
      GmailService.enabled = true;
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('i1', 'ICICI Bank <credit_cards@icicibank.com>', _icici),
            mail('h1', 'HDFC Bank InstaAlerts <alerts@hdfcbank.net>', _hdfc),
          ];
    });

    tearDown(() {
      GmailService.mailboxOverride = null;
      GmailService.enabled = false;
      SmsService.inboxOverride = null;
      SmsService.enabled = false;
    });

    test('lists both emails when SMS import is off', () async {
      final found = await SmsService.scan(now: now, source: AlertSource.email);
      expect(found.map((p) => p.description),
          containsAll(['RAVI STORES', 'LAKSHMI GENERAL STORES']));
      expect(SmsService.emailsLeftForSms, 0);
    });

    // HDFC stops texting debits of up to Rs.500 from 1 January 2027 and
    // ICICI from 7 January: small payments then arrive by email only. An
    // email is left out only for an SMS of the same payment, never because
    // its bank or its size usually comes by SMS.
    test('small payments with no SMS show with SMS import on', () async {
      SmsService.enabled = true;
      SmsService.inboxOverride = () async => [
            // Larger payments the banks still text about.
            RawSms(
                sender: 'VM-HDFCBK',
                body: 'Rs.1,250.00 debited from A/c XX5582 to AMAZON on '
                    '13-12-26.',
                receivedAt: DateTime(2026, 12, 13, 11)),
            RawSms(
                sender: 'JD-ICICIT-S',
                body: 'INR 2,400.00 spent using ICICI Bank Card XX4417 on '
                    '13-Dec-26 on FLIPKART.',
                receivedAt: DateTime(2026, 12, 13, 10)),
            // The same amount as the HDFC email, but from another account.
            RawSms(
                sender: 'VM-SBIUPI',
                body: 'Rs.30.00 debited from A/c XX9001 to CHAI POINT on '
                    '13-12-26.',
                receivedAt: DateTime(2026, 12, 13, 12)),
          ];
      final found = await SmsService.scan(now: now, source: AlertSource.email);
      expect(found.map((p) => p.description),
          containsAll(['RAVI STORES', 'LAKSHMI GENERAL STORES']));
      expect(SmsService.emailsLeftForSms, 0);
    });

    test('counts an email left to the SMS queue', () async {
      SmsService.enabled = true;
      SmsService.inboxOverride = () async => [
            RawSms(
                sender: 'JD-ICICIT-S',
                body: 'INR 50.00 spent using ICICI Bank Card XX4417 on '
                    '13-Dec-26 on UPI-600000000001-RAVI STORES. Avl Limit: INR '
                    '2,45,310.00.',
                receivedAt: DateTime(2026, 12, 13, 12, 52)),
          ];
      final found = await SmsService.scan(now: now, source: AlertSource.email);
      expect(found.map((p) => p.description), ['LAKSHMI GENERAL STORES']);
      expect(SmsService.emailsLeftForSms, 1);
    });

    // The SMS names no card digits, so the two are matched by merchant.
    // Scapia's email used to come out as "SCAPIA" and so showed in both.
    group('a Scapia purchase by SMS and email', () {
      setUp(() {
        GmailService.mailboxOverride = ({required since, to}) async =>
            [GmailService.toRaw(_message('s1', _scapiaFrom, _scapiaHtml))!];
      });

      test('the email waits for the SMS queue', () async {
        SmsService.enabled = true;
        SmsService.inboxOverride = () async => [_scapiaSms()];
        final found =
            await SmsService.scan(now: now, source: AlertSource.email);
        expect(found, isEmpty);
        expect(SmsService.emailsLeftForSms, 1);
        final sms = await SmsService.scan(now: now);
        expect(sms.map((p) => p.description), ['Flipkart']);
      });

      test('importing the SMS hides the email', () async {
        final sms = _scapiaSms();
        final parsed = SmsImport.parse(
            sender: sms.sender, body: sms.body, receivedAt: sms.receivedAt)!;
        await DBService().insertExpense(Expense(
            description: parsed.description,
            amount: parsed.amount,
            date: parsed.date,
            category: 'Shopping',
            paymentMode: 'Card',
            type: DbConstants.txExpense,
            sourceRef: parsed.sourceRef));
        final found =
            await SmsService.scan(now: now, source: AlertSource.email);
        expect(found, isEmpty);
      });

      test('importing the email hides the SMS', () async {
        await DBService().insertExpense(Expense(
            description: 'Flipkart',
            amount: 39200,
            date: DateTime(2026, 12, 13, 13),
            category: 'Shopping',
            paymentMode: 'Card',
            type: DbConstants.txExpense,
            sourceRef: EmailAlerts.refFor('s1')));
        SmsService.enabled = true;
        SmsService.inboxOverride = () async => [_scapiaSms()];
        final found = await SmsService.scan(now: now);
        expect(found, isEmpty);
      });
    });
  });
}
