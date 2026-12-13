import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:finance_tracker/providers/account_provider.dart';
import 'package:finance_tracker/providers/expense_provider.dart';
import 'package:finance_tracker/providers/investment_provider.dart';
import 'package:finance_tracker/providers/settings_provider.dart';
import 'package:finance_tracker/screens/about_screen.dart';
import 'package:finance_tracker/screens/expense_list_screen.dart';
import 'package:finance_tracker/screens/more_screen.dart';
import 'package:finance_tracker/screens/settings_screen.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/utils/build_info.dart';
import 'package:finance_tracker/utils/whats_new.dart';

/// The About page and where the version shows, plus the empty states that
/// tell "nothing recorded" apart from "nothing matches the filters".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;
  DBService.dbNameOverride = 'about_and_empty_states_test.db';

  const testTimeout = Timeout(Duration(seconds: 45));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await DBService().clearAll();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  group('About', () {
    testWidgets('names the version read from the build, and copies it',
        (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
      expect(find.text('Finance Tracker'), findsOneWidget);
      // Nothing is hard-coded: under the test harness the package reports
      // no version, so the page says so rather than inventing one.
      expect(find.text(BuildInfo.friendlyVersion), findsOneWidget);
      expect(find.text('Development build'), findsOneWidget);

      await tester.tap(find.text(BuildInfo.friendlyVersion));
      await tester.pump();
      expect(copied, [BuildInfo.label]);
      expect(find.text('Version copied'), findsOneWidget);
    });

    testWidgets("opens What's new and the guide", (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
      await tester.tap(find.text("What's new"));
      await tester.pumpAndSettle();
      expect(find.text('Version ${WhatsNew.version}'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.text('How to use'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutScreen), findsNothing);
    });
  });

  group('More', () {
    Future<void> pumpMore(WidgetTester tester) async {
      final settings = (await tester.runAsync(() async {
        final s = SettingsProvider();
        await s.load();
        return s;
      }))!;
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: settings,
        child: const MaterialApp(home: MoreScreen()),
      ));
      await tester.pump();
    }

    testWidgets('lists About with the version under it', (tester) async {
      await pumpMore(tester);
      final about = find.text('About Finance Tracker');
      await tester.scrollUntilVisible(about, 300,
          scrollable: find.byType(Scrollable).first);
      expect(about, findsOneWidget);
      expect(find.text(BuildInfo.friendlyVersion), findsOneWidget);

      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(find.byType(AboutScreen), findsOneWidget);
    });

    testWidgets('a search for "version" finds About', (tester) async {
      await pumpMore(tester);
      await tester.enterText(find.byType(TextField), 'version');
      await tester.pump();
      expect(find.text('About Finance Tracker'), findsOneWidget);
    });
  });

  group('Transactions empty states', () {
    Future<void> pumpList(WidgetTester tester) async {
      final (expenses, accounts) = (await tester.runAsync(() async {
        final e = ExpenseProvider();
        await e.ensureYearLoaded(DateTime.now().year);
        final a = AccountProvider();
        await a.fetchAccounts();
        return (e, a);
      }))!;
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<ExpenseProvider>.value(value: expenses),
          ChangeNotifierProvider<AccountProvider>.value(value: accounts),
          ChangeNotifierProvider<InvestmentProvider>(
              create: (_) => InvestmentProvider()),
        ],
        child: const MaterialApp(home: ExpenseListScreen()),
      ));
      await settle(tester);
    }

    testWidgets('an empty month invites adding, not clearing filters',
        (tester) async {
      await pumpList(tester);
      expect(find.text('Nothing recorded yet'), findsOneWidget);
      expect(find.text('Add transaction'), findsOneWidget);
      expect(find.textContaining('clear your filters'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }, timeout: testTimeout);

    testWidgets('a filter that hides everything offers to clear it',
        (tester) async {
      await pumpList(tester);
      await tester.tap(find.text('Income'));
      await tester.pump();
      expect(find.text('Nothing matches'), findsOneWidget);

      await tester.tap(find.text('Clear filters'));
      await tester.pump();
      expect(find.text('Nothing matches'), findsNothing);
      expect(find.text('Nothing recorded yet'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }, timeout: testTimeout);
  });

  testWidgets('Settings shows all seven accent colours on one row',
      (tester) async {
    final (settings, accounts, expenses) = (await tester.runAsync(() async {
      final s = SettingsProvider();
      await s.load();
      final a = AccountProvider();
      await a.fetchAccounts();
      return (s, a, ExpenseProvider());
    }))!;
    // The narrowest phone the layout is checked at.
    tester.view.physicalSize = const Size(360, 780) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: accounts),
        ChangeNotifierProvider.value(value: expenses),
      ],
      child: const MaterialApp(home: SettingsScreen()),
    ));
    await settle(tester);

    final swatches = find.bySemanticsLabel(RegExp(r' accent$'));
    expect(swatches, findsNWidgets(SettingsProvider.seedOptions.length));
    final rows = {
      for (final e in swatches.evaluate())
        tester.getCenter(find.byWidget(e.widget)).dy.round()
    };
    expect(rows, hasLength(1));
    // Each still a comfortable target.
    expect(
        tester.getSize(find.byWidget(swatches.evaluate().first.widget)).width,
        greaterThanOrEqualTo(44));
    expect(find.text('Indigo'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  }, timeout: testTimeout);
}
