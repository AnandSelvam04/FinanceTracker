import 'amount_expression.dart';

/// Money is stored and computed as integer minor units (e.g. paise/cents)
/// to avoid floating-point rounding errors. Convert to/from the double the
/// user types only at the UI edges via these helpers.
class CurrencyFormat {
  CurrencyFormat._();
  static String symbol = '₹';

  /// When true, the on-screen formatters ([formatMoney] and friends) show
  /// "₹ •••••" instead of the figure — for opening the app in front of other
  /// people. Mirrored from `SettingsProvider`. Exports and notifications use
  /// the `…Exact` variants, which ignore it.
  static bool hideAmounts = false;
}

/// What a hidden amount shows: the symbol, so it still reads as money.
String _masked(String symbol) => '$symbol •••••';

/// Largest amount the app accepts, in major units (one trillion).
///
/// Minor units are stored in a 64-bit int, and `.round()` on a double beyond
/// that range throws an unhandled `UnsupportedError` — so pasting `1e300` into
/// an amount field used to crash rather than fail validation. This ceiling is
/// far above any realistic personal-finance figure while leaving plenty of
/// headroom for sums.
const double maxMajorAmount = 1e12;

/// Whether [major] is a finite amount within [maxMajorAmount].
bool isAmountInRange(double major) =>
    major.isFinite && major.abs() <= maxMajorAmount;

/// Converts a user-entered major-unit amount (e.g. 12.50 rupees) to minor
/// units (1250 paise).
///
/// Callers must screen the input with [isAmountInRange] first — [parseMinor]
/// and the CSV importer already do.
int rupeesToMinor(double major) => (major * 100).round();

/// Converts minor units back to a major-unit double for display/parsing.
double minorToMajor(int minor) => minor / 100;

/// Parses a user-entered major-unit amount, or null if it isn't a number.
///
/// Tolerates the digit grouping amounts are shown with ("1,250.50",
/// "12,34,567", "1 250"), so a figure pasted from a bank alert or copied off
/// this app's own screens is accepted rather than rejected as invalid.
///
/// A sum is worked out too: "250+80" is 330 and "1200/3" is 400 (see
/// [evaluateAmountExpression]), so every amount field doubles as a
/// calculator.
double? parseMajor(String input) {
  final digits = withoutCurrency(input).trim().replaceAll(RegExp(r'[,\s]'), '');
  // Only plain figures: double.tryParse would also take "1e3", "NaN" and
  // "Infinity".
  final plain = RegExp(r'^-?(?:\d+\.?\d*|\.\d+)$').hasMatch(digits)
      ? double.tryParse(digits)
      : null;
  if (plain != null || !isAmountExpression(input)) return plain;
  return evaluateAmountExpression(input);
}

/// Parses a user-entered amount string into minor units, or null if it isn't a
/// number or is out of range.
int? parseMinor(String input) {
  final major = parseMajor(input);
  if (major == null || !isAmountInRange(major)) return null;
  return rupeesToMinor(major);
}

/// Groups the digits of a non-negative whole number for display: Indian
/// lakh/crore grouping (12,34,567) for the rupee, thousands (1,234,567) for
/// every other symbol. Unseparated figures like 675300.00 were hard to read at
/// a glance — the one thing a finance screen must not be.
String groupDigits(String digits, {String? symbol}) {
  if (digits.length <= 3) return digits;
  final indian = (symbol ?? CurrencyFormat.symbol) == '₹';
  final last3 = digits.substring(digits.length - 3);
  var rest = digits.substring(0, digits.length - 3);
  final size = indian ? 2 : 3;
  final groups = <String>[];
  while (rest.length > size) {
    groups.insert(0, rest.substring(rest.length - size));
    rest = rest.substring(0, rest.length - size);
  }
  if (rest.isNotEmpty) groups.insert(0, rest);
  return '${groups.join(',')},$last3';
}

/// Decimal places [symbol]'s currency is shown with: none for the yen,
/// which has no minor unit in use, two for the rest. Amounts are still
/// stored in hundredths, so this changes only how they read.
int decimalsFor(String symbol) => symbol == '¥' ? 0 : 2;

/// A major-unit amount with grouped digits and [decimals] places. [minor]
/// should be non-negative; callers handle the sign.
String _grouped(int minor, int decimals, String symbol) {
  final fixed = (minor.abs() / 100).toStringAsFixed(decimals);
  final dot = fixed.indexOf('.');
  final whole = dot < 0 ? fixed : fixed.substring(0, dot);
  final frac = dot < 0 ? '' : fixed.substring(dot);
  return '${minor < 0 ? '-' : ''}${groupDigits(whole, symbol: symbol)}$frac';
}

/// A whole count (reward points, say) with grouped digits, in the base
/// currency's grouping. Masked with the amounts while
/// [CurrencyFormat.hideAmounts] is on.
String formatCount(int n) => CurrencyFormat.hideAmounts
    ? '•••••'
    : '${n < 0 ? '-' : ''}${groupDigits('${n.abs()}', symbol: CurrencyFormat.symbol)}';

/// Formats minor units with the configured currency symbol and its decimals
/// (two, or none for the yen; see [decimalsFor]).
/// Masked while [CurrencyFormat.hideAmounts] is on.
String formatMoney(int minor) => CurrencyFormat.hideAmounts
    ? _masked(CurrencyFormat.symbol)
    : formatMoneyExact(minor);

/// [formatMoney] that always shows the figure: for PDF statements, CSV and
/// notifications, which must not depend on what the screen is hiding.
String formatMoneyExact(int minor) =>
    '${CurrencyFormat.symbol}${_grouped(minor, decimalsFor(CurrencyFormat.symbol), CurrencyFormat.symbol)}';

/// Formats a possibly-negative amount with the minus sign *before* the
/// currency symbol — "-₹75.00", the conventional presentation.
///
/// [formatMoney] puts the symbol first, so a negative value comes out as
/// "₹-75.00". Use this wherever the amount can legitimately be negative
/// (net totals, net worth, balances).
String formatMoneySigned(int minor) => CurrencyFormat.hideAmounts
    ? _masked(CurrencyFormat.symbol)
    : formatMoneySignedExact(minor);

/// [formatMoneySigned] that always shows the figure (see [formatMoneyExact]).
String formatMoneySignedExact(int minor) =>
    '${minor < 0 ? '-' : ''}${formatMoneyExact(minor.abs())}';

/// Like [formatMoney] but with an explicit [symbol], for accounts held in a
/// currency other than the app's base currency.
String formatMoneyIn(String symbol, int minor) => CurrencyFormat.hideAmounts
    ? _masked(symbol)
    : formatMoneyInExact(symbol, minor);

/// [formatMoneyIn] that always shows the figure (see [formatMoneyExact]).
String formatMoneyInExact(String symbol, int minor) =>
    '$symbol${_grouped(minor, decimalsFor(symbol), symbol)}';

/// [formatMoneySigned] with an explicit [symbol], for an account balance that
/// can legitimately be negative — a credit card's balance is what is owed, so
/// it is negative for as long as there is anything on it.
String formatMoneySignedIn(String symbol, int minor) =>
    CurrencyFormat.hideAmounts
        ? _masked(symbol)
        : '${minor < 0 ? '-' : ''}${formatMoneyInExact(symbol, minor.abs())}';

/// Formats minor units rounded to whole major units (no decimals).
String formatMoneyRounded(int minor) => CurrencyFormat.hideAmounts
    ? _masked(CurrencyFormat.symbol)
    : '${CurrencyFormat.symbol}${_grouped((minor / 100).round() * 100, 0, CurrencyFormat.symbol)}';

/// A short figure without the symbol, for tight spaces like a calendar cell:
/// "450", "1.2k", "45k", then lakh/crore ("3.4L", "1.1Cr") for rupees and
/// millions ("2.5M") otherwise. Masked while [CurrencyFormat.hideAmounts] is on.
String formatMoneyCompact(int minor) {
  if (CurrencyFormat.hideAmounts) return '•••';
  final sign = minor < 0 ? '-' : '';
  final major = minor.abs() / 100;
  String scaled(double v, String suffix) {
    final text = v >= 10 ? v.round().toString() : v.toStringAsFixed(1);
    return '$sign${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}$suffix';
  }

  final indian = CurrencyFormat.symbol == '₹' || CurrencyFormat.symbol == '₨';
  if (major < 1000) return '$sign${major.round()}';
  if (indian) {
    if (major < 100000) return scaled(major / 1000, 'k');
    if (major < 10000000) return scaled(major / 100000, 'L');
    return scaled(major / 10000000, 'Cr');
  }
  if (major < 1000000) return scaled(major / 1000, 'k');
  return scaled(major / 1000000, 'M');
}

/// Converts an [amount] in an account currency (minor units) to base-currency
/// minor units using [rate] (base units per 1 account-currency unit).
int toBaseMinor(int amount, double rate) => (amount * rate).round();

/// A major-unit string (e.g. "12.50") for pre-filling edit fields.
String minorToEditString(int minor) => (minor / 100).toStringAsFixed(2);

/// Shared `TextFormField.validator` for a money amount: returns null when the
/// text is a usable amount, or the message to display.
///
/// Centralised so every amount field rejects the same things — notably values
/// past [maxMajorAmount], which used to crash on save rather than fail
/// validation. Pass [allowZero] for caps and budgets that may legitimately be
/// zero.
String? validateAmountField(String? value, {bool allowZero = false}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return 'Enter an amount';
  final major = parseMajor(text);
  if (major == null) return 'Enter a valid amount';
  if (!isAmountInRange(major)) return 'That amount is too large';
  if (major < 0) return 'Enter a positive amount';
  if (!allowZero && major == 0) return 'Enter an amount greater than zero';
  return null;
}
