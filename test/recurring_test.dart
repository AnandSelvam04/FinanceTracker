import 'package:flutter_test/flutter_test.dart';
import 'package:finance_tracker/models/account.dart';
import 'package:finance_tracker/models/expense.dart';
import 'package:finance_tracker/models/recurring_rule.dart';
import 'package:finance_tracker/providers/recurring_provider.dart';
import 'package:finance_tracker/services/db_service.dart';
import 'package:finance_tracker/services/recurring_service.dart';
import 'package:finance_tracker/utils/db_constants.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Expense _expense(String category, String type, DateTime date) => Expense(
      description: 'test',
      amount: 10,
      date: date,
      category: category,
      paymentMode: 'Cash',
      type: type,
    );

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DBService.testFactory = databaseFactoryFfi;

  setUp(() async {
    DBService.dbNameOverride = 'recurring_test.db';
    await DBService().clearAll();
  });

  tearDown(() async {
    await DBService().clearAll();
  });

  group('nextDate advancement', () {
    test('daily and weekly', () {
      final d = DateTime(2026, 3, 10);
      expect(RecurringService.nextDate(d, DbConstants.freqDaily, 10),
          DateTime(2026, 3, 11));
      expect(RecurringService.nextDate(d, DbConstants.freqWeekly, 10),
          DateTime(2026, 3, 17));
    });

    test('monthly clamps to short months (Jan 31 -> Feb 28)', () {
      final jan31 = DateTime(2026, 1, 31);
      final feb = RecurringService.nextDate(jan31, DbConstants.freqMonthly, 31);
      expect(feb, DateTime(2026, 2, 28));
      // Anchored back to 31 in March.
      final mar = RecurringService.nextDate(feb, DbConstants.freqMonthly, 31);
      expect(mar, DateTime(2026, 3, 31));
    });

    test('yearly handles Feb 29 leap anchor', () {
      final leap = DateTime(2024, 2, 29);
      final next = RecurringService.nextDate(leap, DbConstants.freqYearly, 29);
      expect(next, DateTime(2025, 2, 28));
    });
  });

  group('postDueTransactions', () {
    test('catch-up posts one row per elapsed period, then is idempotent',
        () async {
      final db = DBService();
      // Monthly rule that first came due 3 months before "now".
      final now = DateTime(2026, 4, 15);
      await db.insertRecurringRule(RecurringRule(
        description: 'Rent',
        amount: 1000,
        category: 'Bills',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 1, 15),
      ));

      final posted =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(posted, 4); // Jan, Feb, Mar, Apr

      final expenses = await db.getExpenses();
      expect(expenses.length, 4);
      expect(expenses.every((e) => e.type == DbConstants.txExpense), isTrue);

      // Rule advanced past today.
      final rule = (await db.getRecurringRules()).first;
      expect(rule.nextDue.isAfter(now), isTrue);

      // Second call posts nothing.
      final again =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(again, 0);
      expect((await db.getExpenses()).length, 4);
    });

    test('a SIP rule posts to the investments ledger, not expenses', () async {
      final db = DBService();
      final now = DateTime(2026, 3, 15);
      // Monthly SIP first due two months before "now".
      await db.insertRecurringRule(RecurringRule(
        description: 'Index Fund SIP',
        amount: 500000,
        category: 'Mutual Funds',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 1, 15),
        isInvestment: true,
      ));

      final posted =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(posted, 3); // Jan, Feb, Mar

      // Filed as investment contributions, and nothing hit the expenses table.
      final investments = await db.getInvestments();
      expect(investments.length, 3);
      expect(investments.every((i) => i.type == 'Mutual Funds'), isTrue);
      expect(investments.every((i) => i.name == 'Index Fund SIP'), isTrue);
      expect(investments.every((i) => i.amount == 500000), isTrue);
      expect((await db.getExpenses()), isEmpty);

      // Idempotent: a second run adds nothing.
      final again =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(again, 0);
      expect((await db.getInvestments()).length, 3);
    });

    test('stops at the end date and disables the finished rule', () async {
      final db = DBService();
      final now = DateTime(2026, 4, 15);
      // Monthly rule due Jan 15, ending Mar 20: should post Jan/Feb/Mar only.
      await db.insertRecurringRule(RecurringRule(
        description: 'EMI',
        amount: 1000,
        category: 'Bills',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 1, 15),
        endDate: DateTime(2026, 3, 20),
      ));

      final posted =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(posted, 3); // Jan, Feb, Mar — not Apr (past end date)
      expect((await db.getExpenses()).length, 3);

      // The rule is finished, so it is disabled and posts nothing more.
      final rule = (await db.getRecurringRules()).single;
      expect(rule.enabled, isFalse);
      final again =
          await RecurringService.instance.postDueTransactions(now: now);
      expect(again, 0);
    });

    test('an occurrence exactly on the end date still posts', () async {
      final db = DBService();
      await db.insertRecurringRule(RecurringRule(
        description: 'Weekly',
        amount: 100,
        category: 'Other',
        frequency: DbConstants.freqWeekly,
        nextDue: DateTime(2026, 1, 1),
        endDate: DateTime(2026, 1, 15), // Jan 1, 8, 15 fall on/before this
      ));
      final posted = await RecurringService.instance
          .postDueTransactions(now: DateTime(2026, 2, 1));
      expect(posted, 3);
      expect((await db.getRecurringRules()).single.enabled, isFalse);
    });

    test('disabled rules are not posted', () async {
      final db = DBService();
      await db.insertRecurringRule(RecurringRule(
        description: 'Paused',
        amount: 50,
        category: 'Other',
        frequency: DbConstants.freqDaily,
        nextDue: DateTime(2026, 1, 1),
        enabled: false,
      ));
      final posted = await RecurringService.instance
          .postDueTransactions(now: DateTime(2026, 1, 10));
      expect(posted, 0);
      expect(await db.getExpenses(), isEmpty);
    });

    test('a rule on an archived account is paused, not posted', () async {
      final db = DBService();
      final closed = await db.insertAccount(
          Account(name: 'Old bank', type: 'bank', archived: true));
      await db.insertRecurringRule(RecurringRule(
        description: 'Rent',
        amount: 50,
        category: 'Other',
        accountId: closed,
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 1, 1),
      ));
      final posted = await RecurringService.instance
          .postDueTransactions(now: DateTime(2026, 3, 10));
      expect(posted, 0);
      expect(await db.getExpenses(), isEmpty);
      expect((await db.getRecurringRules()).single.enabled, isFalse);
    });
  });

  group('frequentCategories', () {
    test('orders by usage count and excludes other types', () async {
      final db = DBService();
      final recent = DateTime.now().subtract(const Duration(days: 5));
      Future<void> add(String category, String type) => db.insertExpense(
            _expense(category, type, recent),
          );
      await add('Food', DbConstants.txExpense);
      await add('Food', DbConstants.txExpense);
      await add('Food', DbConstants.txExpense);
      await add('Transport', DbConstants.txExpense);
      await add('Salary', DbConstants.txIncome);

      final result =
          await db.frequentCategories(DbConstants.txExpense, days: 90);
      expect(result.first, 'Food');
      expect(result.contains('Transport'), isTrue);
      expect(result.contains('Salary'), isFalse);
    });
  });

  group('nextDate keeps the time of day', () {
    test('monthly', () {
      expect(
          RecurringService.nextDate(
              DateTime(2026, 1, 31, 9, 30), DbConstants.freqMonthly, 31),
          DateTime(2026, 2, 28, 9, 30));
    });

    test('yearly', () {
      expect(
          RecurringService.nextDate(
              DateTime(2028, 2, 29, 18, 5), DbConstants.freqYearly, 29),
          DateTime(2029, 2, 28, 18, 5));
    });
  });

  group('nextDate is DST-safe', () {
    // Duration(days: 1) adds 24 hours, which lands on the wrong wall-clock
    // time (and sometimes the wrong date) on the two days a year a local day
    // is 23 or 25 hours long. Calendar arithmetic keeps the time of day.
    test('daily keeps the wall-clock time and advances exactly one date', () {
      var due = DateTime(2026, 3, 7, 0, 0);
      for (var i = 0; i < 10; i++) {
        final next = RecurringService.nextDate(due, DbConstants.freqDaily, 7);
        expect(next.hour, 0, reason: 'hour drifted on step $i');
        expect(next.minute, 0);
        expect(next.difference(DateTime(due.year, due.month, due.day)).inDays,
            greaterThan(0));
        expect(next.day, DateTime(due.year, due.month, due.day + 1).day);
        due = next;
      }
    });

    test('weekly advances seven calendar days, same weekday and time', () {
      final due = DateTime(2026, 10, 29, 9, 30);
      final next = RecurringService.nextDate(due, DbConstants.freqWeekly, 29);
      expect(next, DateTime(2026, 11, 5, 9, 30));
      expect(next.weekday, due.weekday);
    });

    test('daily rolls over month and year boundaries', () {
      expect(
          RecurringService.nextDate(
              DateTime(2026, 1, 31), DbConstants.freqDaily, 31),
          DateTime(2026, 2, 1));
      expect(
          RecurringService.nextDate(
              DateTime(2026, 12, 31), DbConstants.freqDaily, 31),
          DateTime(2027, 1, 1));
    });
  });

  group('catch-up is bounded', () {
    test('a long-overdue daily rule posts at most the cap in one run',
        () async {
      final db = DBService();
      // nextDue three years back: unbounded catch-up would materialise ~1,100
      // transactions in one launch-blocking pass.
      await db.insertRecurringRule(RecurringRule(
        description: 'Coffee',
        amount: 100,
        category: 'Food',
        frequency: DbConstants.freqDaily,
        nextDue: DateTime(2023, 1, 1),
      ));

      final posted = await RecurringService.instance
          .postDueTransactions(now: DateTime(2026, 1, 1));

      expect(posted, RecurringService.maxOccurrencesPerRun);
      expect((await db.getExpenses()).length,
          RecurringService.maxOccurrencesPerRun);

      // The rule resumes where it left off, so nothing is lost.
      final rule = (await db.getRecurringRules()).single;
      expect(rule.nextDue.isAfter(DateTime(2023, 1, 1)), isTrue);

      final more = await RecurringService.instance
          .postDueTransactions(now: DateTime(2026, 1, 1));
      expect(more, greaterThan(0));
    });
  });

  group('resuming a paused rule', () {
    test('skips the occurrences missed while paused', () async {
      final now = DateTime(2026, 9, 27);
      // Monthly on the 5th, paused since June: June to September were missed.
      await DBService().insertRecurringRule(RecurringRule(
        description: 'Netflix',
        amount: 64900,
        category: 'Bills',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 6, 5),
        enabled: false,
      ));
      final provider = RecurringProvider();
      await provider.fetchRules();

      await provider.toggleEnabled(provider.rules.single, now: now);

      final rule = provider.rules.single;
      expect(rule.enabled, isTrue);
      expect(rule.nextDue, DateTime(2026, 10, 5));
      // Nothing is back-posted for the paused months.
      expect(await RecurringService.instance.postDueTransactions(now: now), 0);
      expect(await DBService().getExpenses(), isEmpty);
    });

    test('keeps the day-of-month anchor while stepping forward', () {
      final rule = RecurringRule(
        description: 'Rent',
        amount: 1,
        category: 'Bills',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 2, 28),
        anchorDay: 31,
        enabled: false,
      );
      expect(RecurringProvider.resumeDate(rule, DateTime(2026, 4, 1)),
          DateTime(2026, 4, 30));
    });

    test('a due date still ahead, or due today, is kept', () {
      RecurringRule rule(DateTime due) => RecurringRule(
            description: 'x',
            amount: 1,
            category: 'Bills',
            frequency: DbConstants.freqMonthly,
            nextDue: due,
            enabled: false,
          );
      final now = DateTime(2026, 9, 27, 18);
      expect(RecurringProvider.resumeDate(rule(DateTime(2026, 10, 3)), now),
          DateTime(2026, 10, 3));
      expect(RecurringProvider.resumeDate(rule(DateTime(2026, 9, 27)), now),
          DateTime(2026, 9, 27));
    });

    test('pausing leaves the due date alone', () async {
      await DBService().insertRecurringRule(RecurringRule(
        description: 'Gym',
        amount: 1,
        category: 'Health',
        frequency: DbConstants.freqMonthly,
        nextDue: DateTime(2026, 6, 5),
      ));
      final provider = RecurringProvider();
      await provider.fetchRules();

      await provider.toggleEnabled(provider.rules.single,
          now: DateTime(2026, 9, 27));

      expect(provider.rules.single.enabled, isFalse);
      expect(provider.rules.single.nextDue, DateTime(2026, 6, 5));
    });
  });
}
