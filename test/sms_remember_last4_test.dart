import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:finance_tracker/models/account.dart';
import 'package:finance_tracker/providers/account_provider.dart';
import 'package:finance_tracker/providers/expense_provider.dart';
import 'package:finance_tracker/providers/investment_provider.dart';
import 'package:finance_tracker/providers/recurring_provider.dart';
import 'package:finance_tracker/screens/sms_review_screen.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/services/sms_service.dart';

/// Renders the review queue from a stand-in inbox, so the notices and fields
/// added for refunds, card bill payments, foreign charges and shared last-4
/// digits are exercised on a real screen. Database work runs inside
/// `tester.runAsync` — see widget_flows_test.dart for why.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;
  DBService.dbNameOverride = 'sms_remember_last4_test.db';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await DBService().clearAll();
    SmsService.enabled = true;
  });

  tearDown(() {
    SmsService.inboxOverride = null;
    SmsService.enabled = false;
  });

  testWidgets(
      'picking the account for an unknown card number saves the number on it',
      (tester) async {
    final now = DateTime.now();
    RawSms icici(String amount, String payee, int minutesAgo) => RawSms(
        sender: 'JD-ICICIT-S',
        body: 'ICICI Bank Credit Card XX6003 debited for INR $amount on '
            '29-Nov-26 for UPI-669913141367-$payee. To dispute call '
            '18001080/SMS BLOCK 6003 to 9215676766',
        receivedAt: now.subtract(Duration(minutes: minutesAgo)));
    SmsService.inboxOverride = () async => [
          icici('78.00', 'NEW JEEV', 1),
          icici('580.00', 'VEDHA', 2),
        ];

    final accounts = (await tester.runAsync(() async {
      await DBService()
          .insertAccount(Account(name: 'Amazon Pay Card', type: 'credit_card'));
      await DBService()
          .insertAccount(Account(name: 'Federal Savings', type: 'bank'));
      final a = AccountProvider();
      await a.fetchAccounts();
      return a;
    }))!;
    final card = accounts.accounts.firstWhere((a) => a.type == 'credit_card');

    await tester.binding.setSurfaceSize(const Size(360, 3000));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AccountProvider>.value(value: accounts),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => InvestmentProvider()),
        ChangeNotifierProvider(create: (_) => RecurringProvider()),
      ],
      child: const MaterialApp(home: SmsReviewScreen()),
    ));
    for (var i = 0; i < 20 && find.byType(Card).evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.textContaining('None of your accounts ends in ••6003'),
        findsNWidgets(2));

    // Pick the card on the first row.
    await tester
        .tap(find.widgetWithText(DropdownButtonFormField<int?>, 'None').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Amazon Pay Card').last);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    expect(accounts.accountById(card.id)!.last4, '6003');
    // The second ₹ row with the same number filled in as well.
    expect(find.textContaining('None of your accounts'), findsNothing);
    expect(
        find.textContaining('Saved ••6003 on Amazon Pay Card'), findsOneWidget);
    final stored = await tester.runAsync(() => DBService().getAccounts());
    expect(stored!.firstWhere((a) => a.id == card.id).last4, '6003');
  });
  testWidgets(
      'an ICICI card with no number saved fills in and keeps the number on import',
      (tester) async {
    final now = DateTime.now();
    RawSms icici(String amount, String payee, int minutesAgo) => RawSms(
        sender: 'JD-ICICIT-S',
        body: 'ICICI Bank Credit Card XX6003 debited for INR $amount on '
            '29-Nov-26 for UPI-669913141367-$payee. To dispute call '
            '18001080/SMS BLOCK 6003 to 9215676766',
        receivedAt: now.subtract(Duration(minutes: minutesAgo)));
    SmsService.inboxOverride = () async => [
          icici('78.00', 'NEW JEEV', 1),
          icici('580.00', 'VEDHA', 2),
        ];

    final accounts = (await tester.runAsync(() async {
      await DBService().insertAccount(
          Account(name: 'ICICI Credit Card', type: 'credit_card'));
      await DBService()
          .insertAccount(Account(name: 'Federal Savings', type: 'bank'));
      final a = AccountProvider();
      await a.fetchAccounts();
      return a;
    }))!;
    final card = accounts.accounts.firstWhere((a) => a.type == 'credit_card');

    await tester.binding.setSurfaceSize(const Size(360, 3000));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AccountProvider>.value(value: accounts),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => InvestmentProvider()),
        ChangeNotifierProvider(create: (_) => RecurringProvider()),
      ],
      child: const MaterialApp(home: SmsReviewScreen()),
    ));
    for (var i = 0; i < 20 && find.byType(Card).evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    // Filled in by name: the card has no number saved.
    expect(find.textContaining('None of your accounts'), findsNothing);
    final dropdowns = tester.widgetList<DropdownButtonFormField<int?>>(
        find.byType(DropdownButtonFormField<int?>));
    expect(dropdowns.map((w) => w.initialValue), [card.id, card.id]);

    await tester.tap(find.widgetWithText(FilledButton, 'Import 2 selected'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    final stored = await tester.runAsync(() => DBService().getAccounts());
    expect(stored!.firstWhere((a) => a.id == card.id).last4, '6003');
    final rows = await tester.runAsync(() => DBService().getExpenses());
    expect(rows!.map((e) => e.accountId), everyElement(card.id));
  });
}
