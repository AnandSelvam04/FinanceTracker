import '../models/budget.dart';
import '../models/recurring_rule.dart';
import 'db_constants.dart';

/// Pure alert-computation logic, kept free of Flutter/DB dependencies so it
/// can be unit-tested and reused by any surface (dashboard banner today,
/// OS notifications later).

/// Share of a budget at which it counts as "nearly spent" — the point the
/// dashboard banner and the budget notifications fire at.
///
/// Defined once here and reused by the budgets screen's progress colours,
/// which previously hardcoded the same 0.9 and would have drifted from it.
const double kBudgetWarnRatio = 0.9;

/// Share of a budget at which the progress bar starts warning, ahead of
/// [kBudgetWarnRatio].
const double kBudgetCautionRatio = 0.7;

class BudgetAlert {
  final String category;

  /// Amount spent and the budget cap, both in minor units.
  final int spent;
  final int budget;

  const BudgetAlert({
    required this.category,
    required this.spent,
    required this.budget,
  });

  /// Share of the cap spent. A cap that rollover has used up entirely (zero)
  /// with spend against it counts as fully strained, ahead of any other.
  double get ratio =>
      budget <= 0 ? (spent > 0 ? spent.toDouble() : 0) : spent / budget;
  bool get isOver => spent > budget;
}

class BillAlert {
  final String description;

  /// Amount in minor units.
  final int amount;
  final DateTime dueDate;

  /// Whole days until due; negative means overdue.
  final int daysUntil;

  const BillAlert({
    required this.description,
    required this.amount,
    required this.dueDate,
    required this.daysUntil,
  });

  bool get isOverdue => daysUntil < 0;
  bool get isToday => daysUntil == 0;
}

/// How the overall monthly cap is named in an alert.
const String kOverallAlertLabel = 'Total spending';

/// Budgets for [year]/[month] whose spend has reached [warnAt] of the cap,
/// most-strained first. [spentForCategory] returns minor-unit spend for a
/// category in that month; [totalSpent], the month's total spend, which the
/// overall monthly cap is checked against (left out, it isn't checked).
/// [capFor] gives the cap to check a budget against — its stored amount
/// plus any rollover carry (see budget_rollover.dart); left out, the stored
/// amount is used.
List<BudgetAlert> budgetAlerts({
  required List<Budget> budgets,
  required int year,
  required int month,
  required int Function(String category) spentForCategory,
  int Function()? totalSpent,
  int Function(Budget budget)? capFor,
  double warnAt = kBudgetWarnRatio,
}) {
  final alerts = <BudgetAlert>[];
  for (final b in budgets) {
    if (b.year != year || b.month != month || b.amount <= 0) continue;
    final cap = capFor?.call(b) ?? b.amount;
    if (b.isOverall) {
      // The overall cap used to be skipped here with nothing checking it
      // anywhere else, so blowing the whole month's budget never warned.
      if (totalSpent == null) continue;
      final alert = BudgetAlert(
          category: kOverallAlertLabel, spent: totalSpent(), budget: cap);
      if (alert.ratio >= warnAt) alerts.add(alert);
      continue;
    }
    final alert = BudgetAlert(
        category: b.category, spent: spentForCategory(b.category), budget: cap);
    if (alert.ratio >= warnAt) alerts.add(alert);
  }
  alerts.sort((a, b) => b.ratio.compareTo(a.ratio));
  return alerts;
}

/// Whole calendar days from [from] to [to], ignoring the time of day.
///
/// Computed in UTC on purpose: subtracting two local midnights spans 23 or 25
/// hours across a DST transition, and `inDays` truncates, so "due tomorrow"
/// rendered as "due today". UTC has no such days, so the count is exact.
int calendarDaysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;

/// Enabled recurring rules due within the next [withinDays] days (or already
/// overdue), soonest first.
List<BillAlert> upcomingBills({
  required List<RecurringRule> rules,
  required DateTime now,
  int withinDays = 3,
}) {
  final alerts = <BillAlert>[];
  for (final r in rules) {
    if (!r.enabled) continue;
    // Only money going out is a bill: not a salary, and not a SIP, which is
    // posted to the investments automatically.
    if (r.isInvestment || r.type != DbConstants.txExpense) continue;
    final days = calendarDaysBetween(now, r.nextDue);
    if (days <= withinDays) {
      alerts.add(BillAlert(
        description: r.description,
        amount: r.amount,
        dueDate: r.nextDue,
        daysUntil: days,
      ));
    }
  }
  alerts.sort((a, b) => a.daysUntil.compareTo(b.daysUntil));
  return alerts;
}

/// Days of the month elapsed before a pace forecast is trusted. On day one or
/// two a single grocery run extrapolates to an absurd month-end figure, so the
/// forecast stays quiet until there is a little history to project from.
const int kMinPaceDays = 3;

/// A straight-line forecast of month-end spend against a budget cap.
class BudgetPace {
  /// Spend so far, the projected month-end spend, and the cap — minor units.
  final int spent;
  final int projected;
  final int cap;

  /// Days left in the month after today (0 on the last day).
  final int daysLeft;

  const BudgetPace({
    required this.spent,
    required this.projected,
    required this.cap,
    required this.daysLeft,
  });

  /// True when the current pace would finish the month above the cap, even
  /// though spend has not crossed it yet — the early warning the plain
  /// progress bar cannot give.
  bool get onTrackToOverspend => spent <= cap && projected > cap;

  /// What can still be spent per remaining day without breaking the cap
  /// (0 when the cap is already spent). On the last day, the whole remainder.
  int get dailyAllowance {
    final left = cap - spent;
    if (left <= 0) return 0;
    return daysLeft <= 0 ? left : left ~/ (daysLeft + 1);
  }
}

/// Share of a cap above which a single payment counts as a one-off for
/// [budgetPace]: a fifth of the month's budget in one go is not everyday
/// spending that repeats daily.
const double kOneOffShareOfCap = 0.2;

/// The total of [amounts] that are each above [kOneOffShareOfCap] of [cap],
/// for [budgetPace]'s `oneOff`.
int oneOffSpend(Iterable<int> amounts, int cap) {
  if (cap <= 0) return 0;
  final floor = cap * kOneOffShareOfCap;
  return amounts.where((a) => a > floor).fold(0, (t, a) => t + a);
}

/// Number of days in [month] of [year].
int daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

/// Forecasts month-end spend for a cap of [cap] in [year]/[month] as of [now],
/// by extrapolating the average daily spend so far.
///
/// Returns null when a forecast would mislead: the month is not the current
/// one (a past month's spend is final; a future month has none), the cap is
/// not positive, or fewer than [kMinPaceDays] days have elapsed.
///
/// [oneOff] is the part of [spent] that will not recur through the month —
/// rent, a big bill, a gadget. It is counted once instead of being spread
/// across every remaining day: rent of ₹25,000 on the 5th otherwise
/// forecast ₹1,50,000 for the month.
BudgetPace? budgetPace({
  required int spent,
  required int cap,
  required int year,
  required int month,
  required DateTime now,
  int oneOff = 0,
}) {
  if (cap <= 0 || now.year != year || now.month != month) return null;
  final elapsed = now.day;
  if (elapsed < kMinPaceDays) return null;
  final total = daysInMonth(year, month);
  final once = oneOff.clamp(0, spent < 0 ? 0 : spent);
  final projected = once + ((spent - once) / elapsed * total).round();
  return BudgetPace(
    spent: spent,
    projected: projected < spent ? spent : projected,
    cap: cap,
    daysLeft: total - elapsed,
  );
}
