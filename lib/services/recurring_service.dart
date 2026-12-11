import '../models/expense.dart';
import '../models/investment.dart';
import '../utils/db_constants.dart';
import 'db_service.dart';

/// Posts due recurring transactions when the app is opened or resumed.
/// No background workers — data only needs to be correct while the app
/// is in use, and a catch-up loop handles gaps between launches.
class RecurringService {
  RecurringService._();
  static final RecurringService instance = RecurringService._();

  bool _running = false;

  /// Advances a due date by one period, keeping monthly/yearly rules
  /// anchored to their original day-of-month where possible.
  static DateTime nextDate(DateTime current, String frequency, int anchorDay) {
    switch (frequency) {
      case DbConstants.freqDaily:
        return _addDays(current, 1);
      case DbConstants.freqWeekly:
        return _addDays(current, 7);
      case DbConstants.freqMonthly:
        return _addMonths(current, 1, anchorDay);
      case DbConstants.freqYearly:
        return _addMonths(current, 12, anchorDay);
      default:
        return _addDays(current, 1);
    }
  }

  /// Adds [days] calendar days, keeping the wall-clock time.
  ///
  /// `Duration(days: 1)` adds 24 hours, which is wrong on the two days a year
  /// a local day is 23 or 25 hours long: a rule due at 00:00 crossing
  /// spring-forward landed at 01:00 the *same* date, so the catch-up loop
  /// could post an extra occurrence or skip one. The DateTime constructor
  /// normalises overflow (day 32 becomes the 1st of the next month) and works
  /// in local calendar terms, so it doesn't drift.
  static DateTime _addDays(DateTime date, int days) => DateTime(
        date.year,
        date.month,
        date.day + days,
        date.hour,
        date.minute,
        date.second,
        date.millisecond,
        date.microsecond,
      );

  /// The last instant of [d]'s calendar day, so an end date is inclusive of
  /// occurrences scheduled at any time on that day.
  static DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59);

  static DateTime _minDate(DateTime a, DateTime b) => a.isBefore(b) ? a : b;

  static DateTime _addMonths(DateTime date, int months, int anchorDay) {
    final targetMonthIndex = date.year * 12 + (date.month - 1) + months;
    final year = targetMonthIndex ~/ 12;
    final month = targetMonthIndex % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    final day = anchorDay > lastDay ? lastDay : anchorDay;
    // Keep the wall-clock time, as [_addDays] does: dropping it moved every
    // monthly and yearly occurrence after the first to midnight.
    return DateTime(year, month, day, date.hour, date.minute, date.second,
        date.millisecond, date.microsecond);
  }

  /// Most occurrences a single rule will post in one run.
  ///
  /// The catch-up loop is unbounded by nature: a daily rule whose `nextDue` is
  /// years in the past — a restored old backup, or a device clock that jumped
  /// — would otherwise materialise thousands of transactions in one
  /// launch-blocking pass. Posting stops at the cap and resumes from there on
  /// the next launch, so nothing is lost, just spread out.
  static const maxOccurrencesPerRun = 366;

  /// Posts every occurrence due on or before today for all enabled rules,
  /// up to [maxOccurrencesPerRun] per rule.
  /// Returns the number of transactions inserted. Idempotent per call.
  Future<int> postDueTransactions({DateTime? now}) async {
    if (_running) return 0;
    _running = true;
    try {
      final today = now ?? DateTime.now();
      final endOfToday =
          DateTime(today.year, today.month, today.day, 23, 59, 59);
      final db = DBService();
      final rules = await db.getRecurringRules();
      final archived = {
        for (final a in await db.getAccounts())
          if (a.archived && a.id != null) a.id!,
      };
      var posted = 0;

      for (final rule in rules) {
        if (!rule.enabled) continue;
        // An archived (closed) account takes no new rows: pause its rules so
        // they show as paused on the Recurring screen. Resuming one starts
        // from the next due date, so nothing missed meanwhile is back-posted.
        if (rule.accountId != null && archived.contains(rule.accountId)) {
          await db.updateRecurringRule(rule.copyWith(enabled: false));
          continue;
        }
        // Never post past the rule's end date (inclusive of that whole day).
        final endLimit = rule.endDate == null
            ? endOfToday
            : _minDate(_endOfDay(rule.endDate!), endOfToday);
        var due = rule.nextDue;
        // Catch-up: one due date per elapsed period.
        final dueDates = <DateTime>[];
        while (
            !due.isAfter(endLimit) && dueDates.length < maxOccurrencesPerRun) {
          dueDates.add(due);
          due = nextDate(due, rule.frequency, rule.anchorDay);
        }
        // The rule is done once its next occurrence would fall past the end
        // date; disable it so it stops being considered on later launches.
        final finished =
            rule.endDate != null && due.isAfter(_endOfDay(rule.endDate!));
        if (dueDates.isEmpty) {
          if (finished) {
            await db.postRecurringOccurrences(
                const [], rule.copyWith(nextDue: due, enabled: false));
          }
          continue;
        }
        final advanced =
            rule.copyWith(nextDue: due, enabled: finished ? false : null);
        // Insert the occurrences and advance nextDue in one transaction so a
        // crash in between can't double-post them on the next launch. A SIP
        // rule files into the investments ledger; every other rule posts a
        // transaction.
        if (rule.isInvestment) {
          await db.postRecurringInvestments([
            for (final d in dueDates)
              Investment(
                name: rule.description,
                amount: rule.amount,
                date: d,
                type: rule.category,
                accountId: rule.accountId,
              ),
          ], advanced);
        } else {
          await db.postRecurringOccurrences([
            for (final d in dueDates)
              Expense(
                description: rule.description,
                amount: rule.amount,
                date: d,
                category: rule.category,
                paymentMode: 'Other',
                type: rule.type,
                accountId: rule.accountId,
              ),
          ], advanced);
        }
        posted += dueDates.length;
      }
      return posted;
    } finally {
      _running = false;
    }
  }
}
