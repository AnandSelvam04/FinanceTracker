import 'dart:convert';

import 'package:finance_tracker/models/expense.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/services/email_alerts.dart';
import 'package:finance_tracker/services/gmail_service.dart';
import 'package:finance_tracker/services/sms_import.dart';
import 'package:finance_tracker/services/sms_service.dart';
import 'package:finance_tracker/utils/dashboard_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:finance_tracker/utils/db_constants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Gmail import: cutting the alert out of an email, reading a Gmail message,
/// and keeping a payment told by both SMS and email from being offered twice.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;
  DBService.dbNameOverride = 'gmail_import_test.db';

  group('EmailAlerts', () {
    test('names the bank from the From line', () {
      expect(EmailAlerts.senderFor('HDFC Bank <alerts@hdfcbank.net>'),
          'HDFCBANK-EMAIL');
      expect(EmailAlerts.senderFor('credit_cards@icicibank.com'),
          'ICICIBANK-EMAIL');
      expect(EmailAlerts.senderFor('SBI <donotreply.sbiatm@alerts.sbi.co.in>'),
          'SBI-EMAIL');
    });

    test('takes the markup out of an HTML email', () {
      final text = EmailAlerts.plainText('<html><head><style>p{color:red}'
          '</style></head><body><p>Dear&nbsp;Customer,</p><table><tr><td>'
          'Amount</td><td>&#8377; 499.00</td></tr></table>'
          '<!-- tracking --><br>Thanks &amp; regards</body></html>');
      expect(text, 'Dear Customer,\nAmount ₹ 499.00\nThanks & regards');
    });

    test('cuts the alert away from a footer the parser would reject', () {
      const email = 'Dear Customer,\n'
          'Rs.499.00 has been debited from account **4821 to VPA '
          'swiggy@ybl on 05-12-26.\n'
          'If you did not do this, call us.\n'
          'Never share your OTP or password with anyone. Click here to '
          'update your details.';
      final alert = EmailAlerts.alertText(email, sender: 'HDFCBANK-EMAIL');
      expect(alert, isNotNull);
      expect(alert, isNot(contains('OTP')));
      final parsed = SmsImport.parse(
          sender: 'HDFCBANK-EMAIL', body: alert!, receivedAt: DateTime(2026));
      expect(parsed!.amount, 49900);
      expect(parsed.last4, '4821');
      expect(parsed.type, DbConstants.txExpense);
    });

    test('reads nothing from mail that is not a transaction', () {
      expect(
          EmailAlerts.alertText(
              'Your statement is ready. Click here to view it.',
              sender: 'HDFCBANK-EMAIL'),
          isNull);
    });
  });

  group('GmailService.toRaw', () {
    String b64(String s) => base64Url.encode(utf8.encode(s));

    gmail.Message message(String html, {String plain = ''}) => gmail.Message(
          id: 'abc123',
          internalDate: '${DateTime(2026, 12, 5, 10).millisecondsSinceEpoch}',
          payload: gmail.MessagePart(
            mimeType: 'multipart/alternative',
            headers: [
              gmail.MessagePartHeader(
                  name: 'From', value: 'Axis Bank <alerts@axisbank.com>'),
            ],
            parts: [
              gmail.MessagePart(
                  mimeType: 'text/plain',
                  body: gmail.MessagePartBody(data: b64(plain))),
              gmail.MessagePart(
                  mimeType: 'text/html',
                  body: gmail.MessagePartBody(data: b64(html))),
            ],
          ),
        );

    test('reads the HTML part when the plain one only points to it', () {
      final raw = GmailService.toRaw(message(
          '<p>INR 1,250.00 spent on Credit Card XX9012 at AMAZON on '
          '05-12-2026.</p><p>Never share your OTP.</p>',
          plain: 'Please view this email in HTML.'))!;
      expect(raw.sender, 'AXISBANK-EMAIL');
      expect(raw.ref, 'email:gmail:abc123');
      expect(raw.receivedAt, DateTime(2026, 12, 5, 10));
      expect(raw.body, isNot(contains('OTP')));
    });

    test('gives null for an email with no transaction in it', () {
      expect(GmailService.toRaw(message('<p>Welcome to net banking!</p>')),
          isNull);
    });
  });

  group('scan from Gmail', () {
    final now = DateTime(2026, 12, 8, 12);

    setUp(() async {
      await DBService().clearAll();
      GmailService.enabled = true;
    });

    tearDown(() {
      GmailService.mailboxOverride = null;
      GmailService.enabled = false;
    });

    RawSms mail(String id, String sender, String body) => RawSms(
        sender: sender,
        body: body,
        receivedAt: now.subtract(const Duration(hours: 5)),
        ref: EmailAlerts.refFor(id));

    test('keeps the Gmail id, and does not re-offer an imported email',
        () async {
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('m1', 'HDFCBANK-EMAIL',
                'Rs.499.00 debited from A/c XX4821 to SWIGGY'),
          ];
      final found = await SmsService.scan(now: now, source: AlertSource.email);
      expect(found.single.sourceRef, 'email:gmail:m1');

      await DBService().insertExpense(
          found.single.toExpense(accountId: null, category: 'Food'));
      expect(
          await SmsService.scan(now: now, source: AlertSource.email), isEmpty);
    });

    test('folds a merchant receipt into the bank alert for the same payment',
        () async {
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('bank', 'HDFCBANK-EMAIL',
                'Rs.499.00 debited from A/c XX4821 to SWIGGY'),
            mail('shop', 'SWIGGY-EMAIL', 'You paid Rs.499.00 to Swiggy'),
          ];
      final found = await SmsService.scan(now: now, source: AlertSource.email);
      expect(found, hasLength(1));
      expect(found.single.last4, '4821');
      expect(found.single.alsoCoversRefs, ['email:gmail:shop']);
    });

    test('reads nothing while email import is off', () async {
      GmailService.enabled = false;
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('m1', 'HDFCBANK-EMAIL',
                'Rs.499.00 debited from A/c XX4821 to SWIGGY'),
          ];
      expect(
          await SmsService.scan(now: now, source: AlertSource.email), isEmpty);
    });
  });

  group('SMS and email of one payment', () {
    final at = DateTime(2026, 12, 5, 10);

    ParsedSms parsed(String sender, String body, {String? ref}) {
      final p = SmsImport.parse(sender: sender, body: body, receivedAt: at)!;
      return ref == null ? p : p.copyWith(sourceRef: ref);
    }

    test('two same-amount alerts from one bank are two payments', () {
      final a = parsed('HDFCBANK-EMAIL', 'Rs.100 debited from A/c XX4821 to X',
          ref: 'email:gmail:1');
      final b = parsed('HDFCBANK-EMAIL', 'Rs.100 debited from A/c XX4821 to X',
          ref: 'email:gmail:2');
      expect(SmsMatching.collapseEchoes([a, b]), hasLength(2));
    });

    test('different accounts are not an echo', () {
      final a = parsed('VM-HDFCBK', 'Rs.100 debited from A/c XX4821 to X');
      final b = parsed('HDFCBANK-EMAIL', 'Rs.100 debited from A/c XX9999 to X',
          ref: 'email:gmail:1');
      expect(SmsMatching.isEcho(a, b), isFalse);
    });

    Expense imported(String ref, {int accountId = 1}) => Expense(
        description: 'SWIGGY',
        amount: 49900,
        date: at,
        category: 'Food',
        paymentMode: 'UPI',
        accountId: accountId,
        sourceRef: ref);

    test('an email is hidden once its SMS was imported, and vice versa', () {
      final email = parsed(
          'HDFCBANK-EMAIL', 'Rs.499.00 debited from A/c XX4821 to SWIGGY',
          ref: 'email:gmail:1');
      final sms =
          parsed('VM-HDFCBK', 'Rs.499.00 debited from A/c XX4821 to SWIGGY');

      final fromSms = imported('sms:vm-hdfcbk:1:abc');
      final fromEmail = imported('email:gmail:9');
      expect(SmsMatching.importedFromOtherSource(email, 1, [fromSms]),
          same(fromSms));
      expect(SmsMatching.importedFromOtherSource(sms, 1, [fromEmail]),
          same(fromEmail));
      // The same kind of source is the sourceRef check's job, not this.
      expect(
          SmsMatching.importedFromOtherSource(email, 1, [fromEmail]), isNull);
      // A different account is a different payment.
      expect(SmsMatching.importedFromOtherSource(email, 2, [fromSms]), isNull);
    });

    test('one imported row hides at most one alert', () {
      final row = imported('sms:vm-hdfcbk:1:abc');
      final claimed = <Object>{};
      final first = parsed(
          'HDFCBANK-EMAIL', 'Rs.499.00 debited from A/c XX4821 to SWIGGY',
          ref: 'email:gmail:1');
      final second = first.copyWith(sourceRef: 'email:gmail:2');
      expect(
          SmsMatching.importedFromOtherSource(first, 1, [row],
              claimed: claimed),
          isNotNull);
      expect(
          SmsMatching.importedFromOtherSource(second, 1, [row],
              claimed: claimed),
          isNull);
    });
  });

  group('new Gmail alerts badge', () {
    final now = DateTime(2026, 12, 8, 12);
    var fetches = 0;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await DBService().clearAll();
      SmsService.clearEmailCount();
      GmailService.enabled = true;
      fetches = 0;
      GmailService.mailboxOverride = ({required since, to}) async {
        fetches++;
        return [
          RawSms(
              sender: 'HDFCBANK-EMAIL',
              body: 'Rs.499.00 debited from A/c XX4821 to SWIGGY',
              receivedAt: now.subtract(const Duration(hours: 1)),
              ref: EmailAlerts.refFor('m1')),
        ];
      };
    });

    tearDown(() {
      GmailService.mailboxOverride = null;
      GmailService.enabled = false;
      SmsService.clearEmailCount();
    });

    test('counts once, then reuses the count until it goes stale', () async {
      Future<int> count(DateTime at, {bool refresh = false}) =>
          SmsService.pendingCount(
              now: at, source: AlertSource.email, refresh: refresh);
      expect(await count(now), 1);
      expect(await count(now.add(const Duration(minutes: 5))), 1);
      expect(fetches, 1);
      await count(now.add(const Duration(minutes: 5)), refresh: true);
      expect(fetches, 2);
      await count(now.add(SmsService.emailCountFresh * 2));
      expect(fetches, 3);
    });

    test('reads zero while email import is off', () async {
      GmailService.enabled = false;
      expect(await SmsService.pendingCount(now: now, source: AlertSource.email),
          0);
      expect(fetches, 0);
    });

    test('leaves out an email whose SMS was already imported', () async {
      await DBService().insertExpense(Expense(
          description: 'SWIGGY',
          amount: 49900,
          date: now.subtract(const Duration(hours: 1)),
          category: 'Food',
          paymentMode: 'UPI',
          sourceRef: 'sms:vm-hdfcbk:1:abc'));
      expect(await SmsService.pendingCount(now: now, source: AlertSource.email),
          0);
    });
  });

  test('the Gmail and SMS shortcuts show only while their import is on', () {
    bool offered(String id, {bool sms = false, bool email = false}) =>
        DashboardLayout.shortcutAvailable(id, sms: sms, email: email);
    expect(offered(DashboardLayout.email), isFalse);
    expect(offered(DashboardLayout.email, email: true), isTrue);
    expect(offered(DashboardLayout.sms, email: true), isFalse);
    expect(offered(DashboardLayout.cards), isTrue);
  });

  group('a payment waiting in both queues', () {
    final now = DateTime(2026, 12, 8, 12);
    final at = now.subtract(const Duration(hours: 2));

    RawSms mail(String id, String body) => RawSms(
        sender: 'HDFCBANK-EMAIL',
        body: body,
        receivedAt: at.add(const Duration(minutes: 1)),
        ref: EmailAlerts.refFor(id));
    RawSms sms(String body) =>
        RawSms(sender: 'VM-HDFCBK', body: body, receivedAt: at);

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await DBService().clearAll();
      GmailService.enabled = true;
      SmsService.enabled = true;
    });

    tearDown(() {
      GmailService.mailboxOverride = null;
      GmailService.enabled = false;
      SmsService.inboxOverride = null;
      SmsService.enabled = false;
    });

    Future<List<String>> gmailQueue() async => [
          for (final p
              in await SmsService.scan(now: now, source: AlertSource.email))
            p.description
        ];

    test('shows only in the SMS queue', () async {
      SmsService.inboxOverride =
          () async => [sms('Rs.499.00 debited from A/c XX4821 to SWIGGY')];
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('1', 'Rs.499.00 debited from A/c XX4821 to SWIGGY'),
            mail('2', 'Rs.1,250.00 debited from A/c XX4821 to AMAZON'),
          ];

      expect(await gmailQueue(), ['AMAZON']);
      // The SMS queue keeps it.
      expect((await SmsService.scan(now: now)).single.description, 'SWIGGY');
    });

    test('one SMS hides one email: two payments of the same amount', () async {
      SmsService.inboxOverride =
          () async => [sms('Rs.100.00 debited from A/c XX4821 to CAFE')];
      GmailService.mailboxOverride = ({required since, to}) async => [
            mail('1', 'Rs.100.00 debited from A/c XX4821 to CAFE'),
            mail('2', 'Rs.100.00 debited from A/c XX4821 to CAFE'),
          ];
      expect(await gmailQueue(), ['CAFE']);
    });

    test('every email shows while SMS import is off', () async {
      SmsService.enabled = false;
      SmsService.inboxOverride =
          () async => [sms('Rs.499.00 debited from A/c XX4821 to SWIGGY')];
      GmailService.mailboxOverride = ({required since, to}) async =>
          [mail('1', 'Rs.499.00 debited from A/c XX4821 to SWIGGY')];
      expect(await gmailQueue(), ['SWIGGY']);
    });

    test('the Gmail badge counts the same as its queue', () async {
      SmsService.clearEmailCount();
      SmsService.inboxOverride =
          () async => [sms('Rs.499.00 debited from A/c XX4821 to SWIGGY')];
      GmailService.mailboxOverride = ({required since, to}) async =>
          [mail('1', 'Rs.499.00 debited from A/c XX4821 to SWIGGY')];
      expect(
          await SmsService.pendingCount(
              now: now, source: AlertSource.email, refresh: true),
          0);
      SmsService.clearEmailCount();
    });
  });
}
