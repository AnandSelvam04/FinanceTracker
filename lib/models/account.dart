import '../utils/currency_format.dart';
import '../utils/db_constants.dart';

class Account {
  final int? id;
  final String name;
  final String type; // cash | bank | upi | credit_card | loan | lent

  /// Opening balance in minor units (paise/cents), in this account's currency.
  final int openingBalance;
  final int? color;

  /// Currency symbol this account is held in; null means the app base currency.
  final String? currency;

  /// Exchange rate to the base currency (base units per 1 account-currency
  /// unit). 1.0 when the account is already in the base currency.
  final double rate;

  /// Last four digits of the account or card number, as they appear in bank
  /// SMS alerts ("A/c XX4821", "Card ending 5678"). Null when the user has not
  /// set one, which simply means SMS import cannot auto-route to this account.
  final String? last4;

  /// Credit-card billing cycle. [statementDay] is the day of the month the
  /// statement is generated (the cycle closes), [dueDay] the day payment is
  /// due. Both null unless the user set a cycle on a credit-card account; used
  /// to compute the amount owed and remind before the due date.
  final int? statementDay;
  final int? dueDay;

  /// A credit card's credit limit, in minor units of its own currency. Null
  /// when not set; with it, the dashboard shows how much of it is used.
  final int? creditLimit;

  /// Id of the credit card whose limit this card draws on, for banks that
  /// issue two cards on one limit (a Visa and a RuPay card, say): spending on
  /// either uses up the same limit. Null when the card has a limit of its own.
  /// The card it points to holds the shared [creditLimit]; see `limitPools`.
  final int? sharedLimitWith;

  /// A credit card's reward points: the balance [rewardPoints] as of
  /// [rewardAsOf], points earned per ₹100 spent ([rewardRate]), and what one
  /// point is worth in this account's currency ([pointValue]). Each null when
  /// not set; see `RewardEstimate` for the running figure.
  final int? rewardPoints;
  final DateTime? rewardAsOf;
  final double? rewardRate;
  final double? pointValue;

  /// Closed but kept: its transactions and history stay, but it is left out
  /// of the lists new transactions are picked from, and raises no reminders.
  final bool archived;

  bool get tracksRewards => rewardRate != null || rewardPoints != null;

  Account({
    this.id,
    required this.name,
    required this.type,
    this.openingBalance = 0,
    this.color,
    this.currency,
    this.rate = 1.0,
    this.last4,
    this.statementDay,
    this.dueDay,
    this.creditLimit,
    this.sharedLimitWith,
    this.rewardPoints,
    this.rewardAsOf,
    this.rewardRate,
    this.pointValue,
    this.archived = false,
  });

  /// A copy with the given fields changed. The nullable card fields take a
  /// `clear…` flag to set them back to null.
  Account copyWith({
    String? name,
    int? openingBalance,
    String? last4,
    bool clearLast4 = false,
    int? statementDay,
    int? dueDay,
    int? creditLimit,
    bool clearCreditLimit = false,
    int? sharedLimitWith,
    bool clearSharedLimitWith = false,
    bool? archived,
  }) =>
      Account(
        id: id,
        name: name ?? this.name,
        type: type,
        openingBalance: openingBalance ?? this.openingBalance,
        color: color,
        currency: currency,
        rate: rate,
        last4: clearLast4 ? null : (last4 ?? this.last4),
        statementDay: statementDay ?? this.statementDay,
        dueDay: dueDay ?? this.dueDay,
        creditLimit:
            clearCreditLimit ? null : (creditLimit ?? this.creditLimit),
        sharedLimitWith: clearSharedLimitWith
            ? null
            : (sharedLimitWith ?? this.sharedLimitWith),
        rewardPoints: rewardPoints,
        rewardAsOf: rewardAsOf,
        rewardRate: rewardRate,
        pointValue: pointValue,
        archived: archived ?? this.archived,
      );

  /// Whether this credit card has a billing cycle configured.
  bool get hasBillingCycle =>
      type == 'credit_card' && statementDay != null && dueDay != null;

  /// The symbol to display this account's amounts in.
  String get symbol => currency ?? CurrencyFormat.symbol;

  /// Whether this account is held in a non-base currency.
  bool get isForeign => currency != null && currency != CurrencyFormat.symbol;

  static const types = ['cash', 'bank', 'upi', 'credit_card', 'loan', 'lent'];

  /// Money borrowed — a personal loan, or from a friend. Its balance is
  /// negative while something is still to repay: borrowing is a transfer
  /// out of it into a bank account, a repayment a transfer into it.
  bool get isLoan => type == 'loan';

  /// Money lent to someone. Its balance is what they still owe you: lending
  /// is a transfer into it, being paid back a transfer out of it.
  bool get isLent => type == 'lent';

  static String typeLabel(String type) {
    switch (type) {
      case 'cash':
        return 'Cash';
      case 'bank':
        return 'Bank';
      case 'upi':
        return 'UPI';
      case 'credit_card':
        return 'Credit Card';
      case 'loan':
        return 'Loan (I owe)';
      case 'lent':
        return 'Money lent';
      default:
        return type;
    }
  }

  Map<String, dynamic> toMap() => {
        DbConstants.colId: id,
        DbConstants.colName: name,
        DbConstants.colType: type,
        DbConstants.colOpeningBalance: openingBalance,
        DbConstants.colColor: color,
        DbConstants.colCurrency: currency,
        DbConstants.colRate: rate,
        DbConstants.colLast4: last4,
        DbConstants.colStatementDay: statementDay,
        DbConstants.colDueDay: dueDay,
        DbConstants.colCreditLimit: creditLimit,
        DbConstants.colSharedLimitWith: sharedLimitWith,
        DbConstants.colRewardPoints: rewardPoints,
        DbConstants.colRewardAsOf: rewardAsOf?.toIso8601String(),
        DbConstants.colRewardRate: rewardRate,
        DbConstants.colPointValue: pointValue,
        DbConstants.colArchived: archived ? 1 : 0,
      };

  factory Account.fromMap(Map<String, dynamic> map) => Account(
        id: map[DbConstants.colId],
        name: map[DbConstants.colName],
        type: map[DbConstants.colType] ?? 'cash',
        openingBalance:
            ((map[DbConstants.colOpeningBalance] ?? 0) as num).round(),
        color: map[DbConstants.colColor],
        currency: map[DbConstants.colCurrency] as String?,
        rate: ((map[DbConstants.colRate] ?? 1.0) as num).toDouble(),
        // Rows/backups from before schema v10 have no last4 column.
        last4: map[DbConstants.colLast4] as String?,
        // Rows/backups from before schema v13 have no billing-cycle columns.
        statementDay: (map[DbConstants.colStatementDay] as num?)?.toInt(),
        dueDay: (map[DbConstants.colDueDay] as num?)?.toInt(),
        // Rows/backups from before schema v18 have no credit limit.
        creditLimit: (map[DbConstants.colCreditLimit] as num?)?.toInt(),
        // Rows/backups from before schema v19 share no limit.
        sharedLimitWith: (map[DbConstants.colSharedLimitWith] as num?)?.toInt(),
        // Rows/backups from before schema v22 have no reward points.
        rewardPoints: (map[DbConstants.colRewardPoints] as num?)?.toInt(),
        rewardAsOf: map[DbConstants.colRewardAsOf] == null
            ? null
            : DateTime.tryParse(map[DbConstants.colRewardAsOf] as String),
        rewardRate: (map[DbConstants.colRewardRate] as num?)?.toDouble(),
        pointValue: (map[DbConstants.colPointValue] as num?)?.toDouble(),
        // Rows/backups from before schema v23 are all open.
        archived: ((map[DbConstants.colArchived] ?? 0) as num) != 0,
      );
}
