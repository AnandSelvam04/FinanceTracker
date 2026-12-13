import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:finance_tracker/models/account.dart';
import 'package:finance_tracker/models/expense.dart';
import 'package:finance_tracker/providers/account_provider.dart';
import 'package:finance_tracker/providers/expense_provider.dart';
import 'package:finance_tracker/providers/investment_provider.dart';
import 'package:finance_tracker/providers/recurring_provider.dart';
import 'package:finance_tracker/screens/sms_review_screen.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/services/email_alerts.dart';
import 'package:finance_tracker/services/gmail_service.dart';
import 'package:finance_tracker/services/sms_service.dart';

/// The review queue reading Gmail: its alerts show as cards, and a payment
/// already imported from SMS is not offered a second time.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;
  DBService.dbNameOverride = 'gmail_review_screen_test.db';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await DBService().clearAll();
    GmailService.enabled = true;
  });

  tearDown(() {
    GmailService.mailboxOverride = null;
    GmailService.enabled = false;
  });

  testWidgets('lists Gmail alerts, minus one already imported by SMS',
      (tester) async {
    final now = DateTime.now();
    RawSms mail(String id, String body) => RawSms(
        sender: 'HDFCBANK-EMAIL',
        body: body,
        receivedAt: now.subtract(const Duration(minutes: 5)),
        ref: EmailAlerts.refFor(id));
    GmailService.mailboxOverride = ({required since, to}) async => [
          mail('1', 'Rs.499.00 debited from A/c XX4821 to SWIGGY'),
          mail('2', 'Rs.1,250.00 debited from A/c XX4821 to AMAZON'),
        ];

    final accounts = (await tester.runAsync(() async {
      final id = await DBService().insertAccount(
          Account(name: 'HDFC Savings', type: 'bank', last4: '4821'));
      // The Swiggy payment, imported from its SMS earlier.
      await DBService().insertExpense(Expense(
          description: 'SWIGGY',
          amount: 49900,
          date: now.subtract(const Duration(minutes: 6)),
          category: 'Food',
          paymentMode: 'UPI',
          accountId: id,
          sourceRef: 'sms:vm-hdfcbk:1:abc'));
      final a = AccountProvider();
      await a.fetchAccounts();
      return a;
    }))!;

    await tester.binding.setSurfaceSize(const Size(360, 2000));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AccountProvider>.value(value: accounts),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => InvestmentProvider()),
        ChangeNotifierProvider(create: (_) => RecurringProvider()),
      ],
      child:
          const MaterialApp(home: SmsReviewScreen(source: AlertSource.email)),
    ));
    for (var i = 0; i < 20 && find.byType(Card).evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    expect(tester.takeException(), isNull);
    expect(find.text('Import from Gmail'), findsOneWidget);
    expect(find.text('AMAZON'), findsWidgets);
    expect(find.text('SWIGGY'), findsNothing);
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('refused Gmail access offers Connect Gmail, not Try again',
      (tester) async {
    GmailService.mailboxOverride = ({required since, to}) async =>
        throw const GmailException(
            'Gmail refused access. Tap Connect Gmail to allow it again.',
            needsAccess: true);
    final accounts = (await tester.runAsync(() async {
      final a = AccountProvider();
      await a.fetchAccounts();
      return a;
    }))!;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AccountProvider>.value(value: accounts),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => InvestmentProvider()),
        ChangeNotifierProvider(create: (_) => RecurringProvider()),
      ],
      child:
          const MaterialApp(home: SmsReviewScreen(source: AlertSource.email)),
    ));
    for (var i = 0;
        i < 20 && find.text('Connect Gmail').evaluate().isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Gmail refused access'), findsOneWidget);
    expect(find.text('Connect Gmail'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });
}
