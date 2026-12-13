import 'dart:convert';
import 'dart:io';

import 'package:another_telephony/telephony.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/account.dart';
import '../models/category_rule.dart';
import '../models/expense.dart';
import '../models/investment.dart';
import '../services/db_service.dart';
import '../utils/app_logger.dart';
import '../utils/currency_format.dart';
import '../utils/db_constants.dart';
import 'category_memory.dart';
import 'category_rules.dart';
import 'investment_merchants.dart';
import 'merchant_categories.dart';
import 'card_limit_readings.dart';
import 'gmail_service.dart';
import 'sms_import.dart';

/// Where a review queue's alerts come from: the phone's SMS inbox, or bank
/// alert emails in Gmail ([GmailService]). Both go through the same parser
/// and review; each keeps its own "reviewed through" mark.
enum AlertSource {
  sms,
  email;

  String get _reviewedKey =>
      this == sms ? 'smsReviewedThrough' : 'emailReviewedThrough';
}

/// Reads the device SMS inbox and hands each message to [SmsImport].
///
/// This is the only file that touches the telephony plugin, so everything that
/// can be unit-tested lives in [SmsImport] instead. Nothing here posts a
/// transaction — [scan] returns candidates for the review queue.
class SmsService {
  SmsService._();

  /// How far back a scan looks when there is no earlier review to go from.
  ///
  /// Deliberately short: it keeps the first run from dumping months of history
  /// into the queue. After that the review screen scans from the last time the
  /// queue was cleared instead (see [scanStartSince]), so a gap of a week
  /// between visits no longer loses the week's alerts.
  static const defaultWindow = Duration(days: 2);

  /// The furthest back a "since last review" scan reaches, however long ago
  /// that review was — the same cap as the widest preset, so coming back after
  /// months doesn't bury the queue under a season of alerts.
  static const maxCatchUp = Duration(days: 30);

  /// Overlap kept before the last review, for alerts that arrive late (banks
  /// sometimes text hours after the payment). Anything already imported or
  /// dismissed is filtered out anyway, so the overlap costs nothing.
  static const _reviewOverlap = Duration(days: 1);

  static const _kIgnoredMerchants = ignoredMerchantsKey;
  static const _kInvestmentMerchants = investmentMerchantsKey;

  /// Where the "Always ignore" list and the remembered investment merchants
  /// are kept; named so backups can carry them.
  static const ignoredMerchantsKey = 'smsIgnoredMerchants';
  static const investmentMerchantsKey = 'smsInvestmentMerchants';

  /// Where a default scan starts: a day before [reviewedThrough] — the moment
  /// the review queue was last left empty — but never less than
  /// [defaultWindow] ago nor more than [maxCatchUp] ago. With no review yet,
  /// just [defaultWindow].
  static DateTime scanStartSince(DateTime? reviewedThrough, DateTime now) {
    final shortest = now.subtract(defaultWindow);
    if (reviewedThrough == null) return shortest;
    final earliest = now.subtract(maxCatchUp);
    final start = reviewedThrough.subtract(_reviewOverlap);
    if (start.isAfter(shortest)) return shortest;
    if (start.isBefore(earliest)) return earliest;
    return start;
  }

  /// When the review queue was last left empty, or null if it never was.
  ///
  /// Recorded only once every found message has been imported or dismissed:
  /// moving it forward on every scan would skip messages the user looked at
  /// but left for later.
  static Future<DateTime?> reviewedThrough(
      [AlertSource source = AlertSource.sms]) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(source._reviewedKey);
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (e, s) {
      AppLogger.error('Reading the SMS review mark failed', e, s);
      return null;
    }
  }

  /// Records that every message up to [at] has been dealt with. Never moves the
  /// mark backwards, so a narrow custom-range scan can't undo a wider one.
  static Future<void> markReviewedThrough(DateTime at,
      [AlertSource source = AlertSource.sms]) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = prefs.getInt(source._reviewedKey);
      final ms = at.millisecondsSinceEpoch;
      if (current != null && current >= ms) return;
      await prefs.setInt(source._reviewedKey, ms);
    } catch (e, s) {
      AppLogger.error('Saving the SMS review mark failed', e, s);
    }
  }

  /// Merchants the user chose to never be offered again, as
  /// [CategoryMemory.merchantKey]s.
  static Future<Set<String>> ignoredMerchants() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_kIgnoredMerchants) ?? const []).toSet();
    } catch (e, s) {
      AppLogger.error('Reading ignored SMS merchants failed', e, s);
      return <String>{};
    }
  }

  static Future<void> _saveIgnoredMerchants(Set<String> keys) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kIgnoredMerchants, keys.toList()..sort());
    } catch (e, s) {
      AppLogger.error('Saving ignored SMS merchants failed', e, s);
    }
  }

  /// Stops offering messages from the merchant named [description] (a wallet
  /// top-up, an EMI already tracked as a recurring rule). Returns the key it
  /// was stored under, or null when the name has nothing to key on.
  static Future<String?> ignoreMerchant(String description) async {
    final key = CategoryMemory.merchantKey(description);
    if (key.isEmpty) return null;
    await _saveIgnoredMerchants({...await ignoredMerchants(), key});
    return key;
  }

  /// Offers messages from the merchant stored under [key] again.
  static Future<void> unignoreMerchant(String key) async {
    final keys = await ignoredMerchants();
    if (keys.remove(key)) await _saveIgnoredMerchants(keys);
  }

  /// Merchants the user imported as an investment, as
  /// [CategoryMemory.merchantKey] → the type and holding name used, so the
  /// next alert from the same merchant arrives already set up that way.
  static Future<Map<String, InvestmentHint>> investmentMerchants() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kInvestmentMerchants);
      if (raw == null) return {};
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final e in map.entries)
          if (e.value is Map)
            e.key: InvestmentHint(
              type: (e.value as Map)['type'] as String? ?? '',
              name: (e.value as Map)['name'] as String? ?? '',
            ),
      }..removeWhere((_, h) => h.type.isEmpty);
    } catch (e, s) {
      AppLogger.error('Reading SMS investment merchants failed', e, s);
      return {};
    }
  }

  /// Records how each imported draft was filed: [investments] as their merchant
  /// → type/name, and [expenses] removed from the map, so switching a merchant
  /// back to Expense stops it being pre-set as an investment.
  static Future<void> rememberInvestmentChoices({
    required Iterable<SmsDraft> investments,
    required Iterable<SmsDraft> expenses,
  }) async {
    final map = await investmentMerchants();
    var changed = false;
    for (final d in expenses) {
      changed |=
          map.remove(CategoryMemory.merchantKey(d.parsed.description)) != null;
    }
    for (final d in investments) {
      final key = CategoryMemory.merchantKey(d.parsed.description);
      if (key.isEmpty) continue;
      map[key] = InvestmentHint(type: d.investmentType, name: d.description);
      changed = true;
    }
    if (!changed) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _kInvestmentMerchants,
          jsonEncode({
            for (final e in map.entries)
              e.key: {'type': e.value.type, 'name': e.value.name},
          }));
    } catch (e, s) {
      AppLogger.error('Saving SMS investment merchants failed', e, s);
    }
  }

  /// Whether [parsed] comes from a merchant in [ignored]. A transfer names no
  /// merchant, so it is never hidden this way.
  static bool isIgnored(ParsedSms parsed, Set<String> ignored) =>
      !parsed.isTransfer &&
      ignored.contains(CategoryMemory.merchantKey(parsed.description));

  /// Whether the user has switched SMS import on in Settings. Mirrored here
  /// from SettingsProvider so the service can refuse to read the inbox
  /// without reaching into the widget tree — see [SettingsProvider].
  static bool enabled = false;

  /// Set by tests to stand in for the plugin. Production leaves this null.
  static Future<List<RawSms>> Function()? inboxOverride;

  /// Whether SMS import can work at all here. Android-only: the plugin has no
  /// implementation on other platforms, and reading another app's inbox is not
  /// a thing iOS permits.
  static bool get isSupported {
    if (inboxOverride != null) return true;
    try {
      return Platform.isAndroid;
    } on UnsupportedError {
      // Platform throws under the test harness rather than reporting a host OS.
      return false;
    }
  }

  /// Asks for the SMS permission, returning whether it is granted after.
  /// Safe to call again; Android shows the dialog only until the user has
  /// answered it.
  ///
  /// Asked through permission_handler rather than the telephony plugin. That
  /// plugin keeps a single reply slot for every method call it handles, so a
  /// second call arriving while its permission dialog is open takes the slot,
  /// and answering the dialog then replies to an already-answered call. The
  /// activity dies with "Reply already submitted" — easy to hit here, because
  /// the dashboard's unread-SMS badge reads the inbox on its own while the
  /// dialog is up.
  ///
  /// That alone was not enough: the published plugin also claimed every other
  /// plugin's permission result, this one included, and crashed the same way.
  /// The copy in third_party/another_telephony is patched not to.
  static Future<bool> requestPermission() async {
    if (!isSupported || !enabled) return false;
    // A test's stand-in inbox needs no permission (see [isSupported]).
    if (inboxOverride != null) return true;
    try {
      final asked = Stopwatch()..start();
      final granted = (await Permission.sms.request()).isGranted;
      // Nobody answers a permission dialog this fast: a refusal that comes
      // straight back means Android never showed one.
      _refusedWithoutDialog =
          !granted && asked.elapsed < const Duration(milliseconds: 700);
      return granted;
    } catch (e, s) {
      AppLogger.error('SMS permission request failed', e, s);
      return false;
    }
  }

  /// The last request was refused without Android showing its dialog. The
  /// permission's reported status does not say so for a sideloaded build:
  /// permission_handler only calls a permission "permanently denied" once a
  /// dialog has been refused, and here there never was one.
  static bool _refusedWithoutDialog = false;

  /// Whether the SMS permission is already granted. Every inbox read checks
  /// this first, so the telephony plugin is never the one to ask for it (see
  /// [requestPermission]).
  static Future<bool> hasPermission() async {
    if (inboxOverride != null) return true;
    if (!isSupported) return false;
    try {
      return await Permission.sms.isGranted;
    } catch (e, s) {
      AppLogger.error('Reading the SMS permission state failed', e, s);
      return false;
    }
  }

  /// Whether asking again cannot help: the user refused twice, or Android is
  /// withholding the permission outright.
  ///
  /// A build installed from a file rather than a store hits the second case.
  /// SMS is a *restricted* permission, released only by the installer, so the
  /// request is refused without a dialog and the phone's own permission
  /// screen shows "Allow" greyed out.
  static Future<bool> isPermissionBlocked() async {
    if (inboxOverride != null || !isSupported) return false;
    try {
      final status = await Permission.sms.status;
      if (status.isGranted) return false;
      return _refusedWithoutDialog ||
          status.isPermanentlyDenied ||
          status.isRestricted;
    } catch (e, s) {
      AppLogger.error('Reading the SMS permission state failed', e, s);
      return false;
    }
  }

  /// Opens this app's page in Android's settings, where the permission can be
  /// changed by hand when Android is not withholding it.
  static Future<void> openPermissionSettings() async {
    try {
      await openAppSettings();
    } catch (e, s) {
      AppLogger.error('Opening the app settings failed', e, s);
    }
  }

  /// Parses recent inbox messages into candidate transactions.
  ///
  /// Drops anything already imported or previously dismissed, so calling this
  /// repeatedly never re-offers the same message. Newest first.
  ///
  /// The scanned window is the last [window] by default. Pass [from] (and
  /// optionally [to]) to scan an explicit date range instead — the review
  /// screen uses this to scan since the last review, and so a user can pull in
  /// older messages. Pass [includeDismissed] to surface messages the user
  /// rejected earlier (and those from ignored merchants), so a wrongly
  /// dismissed one can be recovered.
  ///
  /// With [source] set to [AlertSource.email] the alerts are read from Gmail
  /// instead, which throws [GmailException] when it can't be reached.
  static Future<List<ParsedSms>> scan({
    Duration window = defaultWindow,
    DateTime? now,
    DateTime? from,
    DateTime? to,
    bool includeDismissed = false,
    AlertSource source = AlertSource.sms,
  }) async {
    final email = source == AlertSource.email;
    // Checked here as well as at the permission gate, so no code path can read
    // the inbox while the setting is off.
    if (email
        ? (!GmailService.isSupported || !GmailService.enabled)
        : (!isSupported || !enabled)) {
      return const [];
    }
    final lower = from ?? (now ?? DateTime.now()).subtract(window);
    final seen =
        await DBService().existingSourceRefs(includeIgnored: !includeDismissed);
    final messages = email
        ? await GmailService.fetch(since: lower, to: to, skipRefs: seen)
        : await _inbox(since: lower);
    final ignored =
        includeDismissed ? const <String>{} : await ignoredMerchants();

    final parsed = <ParsedSms>[];
    final readings = <LimitReading>[];
    final pointReadings = <LimitReading>[];
    for (final sms in messages) {
      if (sms.receivedAt.isBefore(lower)) continue;
      if (to != null && sms.receivedAt.isAfter(to)) continue;
      if (SmsImport.isNonBankSender(sms.sender)) continue;
      // A card's "Avl Lmt" is worth keeping even from a message already
      // imported or dismissed: it checks the card's figures against the
      // bank's.
      final reading = CardLimitReadings.fromSms(sms.body, sms.receivedAt);
      if (reading != null) readings.add(reading);
      final points = CardLimitReadings.pointsFromSms(sms.body, sms.receivedAt);
      if (points != null) pointReadings.add(points);
      var candidate = SmsImport.parse(
        sender: sms.sender,
        body: sms.body,
        receivedAt: sms.receivedAt,
      );
      final ref = sms.ref;
      if (candidate != null && ref != null) {
        candidate = candidate.copyWith(sourceRef: ref);
      }
      if (candidate == null || seen.contains(candidate.sourceRef)) continue;
      if (isIgnored(candidate, ignored)) continue;
      parsed.add(candidate);
    }
    await CardLimitReadings.record(readings);
    await CardLimitReadings.points.record(pointReadings);
    // Pair up the two alerts one movement produces before sorting, so a card
    // payment shows as a single transfer rather than a debit and a credit.
    // An email can also repeat itself: the bank's alert and the merchant's
    // receipt for one purchase.
    final collapsed = SmsMatching.collapseTransferPairs(
        email ? SmsMatching.collapseEchoes(parsed) : parsed)
      ..sort((a, b) => b.date.compareTo(a.date));
    final upper = to ?? now ?? DateTime.now();
    final unimported =
        await _withoutOtherSourceEchoes(collapsed, from: lower, to: upper);
    if (!email) return unimported;
    final kept = await _withoutSmsEchoes(unimported, from: lower, to: upper);
    emailsLeftForSms = unimported.length - kept.length;
    return kept;
  }

  /// How many alert emails the latest Gmail scan left out because the phone
  /// has an SMS for the same payment, which the SMS queue offers instead. The
  /// Gmail queue says so, so a missing email isn't taken for a fault.
  static int emailsLeftForSms = 0;

  /// [emails] without the ones whose payment the phone also has an SMS for.
  ///
  /// With both imports on, a payment waiting in both queues would be offered
  /// twice — and imported twice, by someone who works through one queue and
  /// then the other. The SMS is the one kept: it arrives first, and its
  /// queue already handles it. Any SMS counts, whatever became of it: one
  /// waiting shows in the SMS queue, one imported is in the ledger, and one
  /// dismissed was a payment the user turned down. Only the phone's inbox is
  /// read for this, never Gmail again, and only while SMS import is on and
  /// allowed. Each SMS hides at most one email.
  static Future<List<ParsedSms>> _withoutSmsEchoes(List<ParsedSms> emails,
      {required DateTime from, required DateTime to}) async {
    if (emails.isEmpty || !isSupported || !enabled) return emails;
    // An echo can be a day either side of the scanned span.
    const slack = Duration(days: 1);
    final start = from.subtract(slack);
    final end = to.add(slack);
    final sms = <ParsedSms>[];
    for (final m in await _inbox(since: start)) {
      if (m.receivedAt.isBefore(start) || m.receivedAt.isAfter(end)) continue;
      if (SmsImport.isNonBankSender(m.sender)) continue;
      final parsed = SmsImport.parse(
          sender: m.sender, body: m.body, receivedAt: m.receivedAt);
      if (parsed != null) sms.add(parsed);
    }
    if (sms.isEmpty) return emails;
    final used = <int>{};
    final kept = <ParsedSms>[];
    for (final e in emails) {
      var echoed = false;
      for (var i = 0; i < sms.length; i++) {
        if (used.contains(i) || !SmsMatching.isEcho(sms[i], e)) continue;
        used.add(i);
        echoed = true;
        break;
      }
      if (!echoed) kept.add(e);
    }
    return kept;
  }

  /// [found] without the alerts whose payment was already imported from the
  /// other kind of alert (see [SmsMatching.importedFromOtherSource]). With
  /// SMS and email import both on, every payment arrives both ways; done
  /// here so the review queue and the dashboard badge agree.
  static Future<List<ParsedSms>> _withoutOtherSourceEchoes(
      List<ParsedSms> found,
      {required DateTime from,
      required DateTime to}) async {
    if (found.isEmpty) return found;
    final db = DBService();
    final existing = (await db.getExpensesByDateRange(
            from.subtract(const Duration(days: 2)),
            to.add(const Duration(days: 2))))
        .where((e) => SmsImport.isSmsSourceRef(e.sourceRef))
        .toList();
    if (existing.isEmpty) return found;
    final accounts = [
      for (final a in await db.getAccounts())
        if (!a.archived) a
    ];
    final claimed = <Object>{};
    return [
      for (final p in found)
        if (SmsMatching.importedFromOtherSource(
                p, p.matchAccount(accounts)?.id, existing,
                claimed: claimed) ==
            null)
          p
    ];
  }

  /// How many new transaction alerts are waiting since the last review, for
  /// the badge on the dashboard's Import SMS shortcut. Zero when import is off
  /// or the permission hasn't been granted: this never asks for it (a refused
  /// inbox read is caught in [_inbox] and reads as empty), so opening the
  /// dashboard can't pop a permission dialog.
  ///
  /// For [AlertSource.email] the count needs Gmail, so it is kept for
  /// [emailCountFresh] rather than refetched on every visit to the dashboard
  /// (pass [refresh] after a review to recount at once). It never asks for
  /// access, and reads as zero when Gmail can't be reached.
  static Future<int> pendingCount({
    DateTime? now,
    AlertSource source = AlertSource.sms,
    bool refresh = false,
  }) async {
    final at = now ?? DateTime.now();
    if (source == AlertSource.email) {
      if (!GmailService.isSupported || !GmailService.enabled) return 0;
      final cached = _emailCount;
      if (!refresh &&
          cached != null &&
          at.difference(cached.at).abs() < emailCountFresh) {
        return cached.count;
      }
      try {
        final found = await scan(
            now: at,
            from: scanStartSince(await reviewedThrough(source), at),
            source: source);
        _emailCount = (count: found.length, at: at);
        return found.length;
      } on GmailException catch (e) {
        AppLogger.error('Counting new Gmail alerts failed', e);
        return 0;
      }
    }
    if (!isSupported || !enabled) return 0;
    final found =
        await scan(now: at, from: scanStartSince(await reviewedThrough(), at));
    return found.length;
  }

  /// How long a count of new Gmail alerts is reused for the badge.
  static const emailCountFresh = Duration(minutes: 15);

  static ({int count, DateTime at})? _emailCount;

  /// Forgets the cached Gmail count, so the next [pendingCount] fetches.
  static void clearEmailCount() => _emailCount = null;

  /// Reads raw inbox rows, translating the plugin's message type into
  /// [RawSms] so nothing above this line depends on the plugin's classes.
  ///
  /// Only messages received at or after [since] are fetched. The filter runs
  /// in the content provider's query, so a scan of the last few days doesn't
  /// pull an inbox of tens of thousands of messages over the platform channel
  /// just to throw nearly all of them away — [pendingCount] runs this every
  /// time the dashboard opens. The caller still checks the window itself.
  static Future<List<RawSms>> _inbox({required DateTime since}) async {
    final override = inboxOverride;
    if (override != null) return override();
    // Never reach the plugin without the permission in hand: it would ask for
    // it itself, down the crashing path described in [requestPermission].
    if (!await hasPermission()) return const [];
    try {
      final messages = await Telephony.instance.getInboxSms(
        columns: [SmsColumn.ADDRESS, SmsColumn.BODY, SmsColumn.DATE],
        filter: SmsFilter.where(SmsColumn.DATE)
            .greaterThanOrEqualTo('${since.millisecondsSinceEpoch}'),
      );
      return [
        for (final m in messages)
          if (m.body != null && m.body!.isNotEmpty)
            RawSms(
              sender: m.address ?? '',
              body: m.body!,
              receivedAt: DateTime.fromMillisecondsSinceEpoch(
                  m.date ?? DateTime.now().millisecondsSinceEpoch),
            ),
      ];
    } catch (e, s) {
      // A revoked permission or an OEM that blocks inbox reads surfaces here.
      // An empty scan reads as "nothing found", which is the right outcome.
      AppLogger.error('Reading the SMS inbox failed', e, s);
      return const [];
    }
  }
}

/// One inbox message, decoupled from the plugin's own type.
class RawSms {
  final String sender;
  final String body;
  final DateTime receivedAt;

  /// The stored id to use instead of one worked out from the message, for an
  /// alert whose source has stable ids of its own (a Gmail message).
  final String? ref;

  const RawSms({
    required this.sender,
    required this.body,
    required this.receivedAt,
    this.ref,
  });
}

/// A candidate paired with the choices the review screen lets the user change
/// before it is posted.
class SmsDraft {
  final ParsedSms parsed;
  int? accountId;

  /// Receiving account, for a transfer only.
  int? toAccountId;
  String category;
  bool selected;

  /// The label this row is saved under. Starts from the parsed merchant/sender
  /// but is editable on the review screen, so a cryptic "UPI/..." can be given
  /// a name the user recognises before it is posted.
  String description;

  /// How the payment was made. Starts from the message ("by UPI") or, failing
  /// that, the matched account's type; editable on the review screen.
  String paymentMode;

  /// The amount in the account's currency, entered on the review screen when
  /// the message quoted a foreign charge ("USD 12.99" on a rupee card) whose
  /// converted figure only the bank knows. Null means use the parsed amount.
  int? amountOverride;

  /// When true, this debit is recorded as a contribution to the investments
  /// ledger (a SIP, a stock purchase) instead of as spending. Only offered for
  /// plain expense drafts — see [canBeInvestment].
  bool asInvestment;

  /// The instrument an investment draft is filed under (Stocks, Mutual Funds,
  /// …). Ignored unless [asInvestment] is set.
  String investmentType;

  /// When true, a message read as a transfer is recorded as spending instead.
  /// Money sent to someone else's account — family, a landlord — names two
  /// account numbers just like a move between your own. See [canBeExpense].
  bool asExpense;

  /// Why the draft arrived already set as an investment, if it did: this
  /// merchant was imported as one before, or its name looks like one. Shown on
  /// the card so the user can see (and undo) the choice.
  InvestmentSuggestion get investmentSuggestion => _investmentSuggestion;
  InvestmentSuggestion _investmentSuggestion;

  /// A hand-entered transaction this message appears to duplicate. Set means
  /// the draft starts unselected — importing it would record the same spend
  /// twice.
  Expense? duplicateOf;

  /// Set when [category] came from how this merchant was filed before, rather
  /// than from the default. Shown on the card so a wrong recall is obvious.
  final String? recalledCategory;

  /// Set when [category] is a guess from the merchant's name (see
  /// [MerchantCategories]) because it has never been filed before.
  final String? guessedCategory;

  /// The auto-categorise rule that set [category], if one did. It beats both
  /// [recalledCategory] and [guessedCategory]: the user wrote it on purpose.
  /// Its tag is added to the note on import while the category is still the
  /// rule's.
  CategoryRule? get rule => _rule;
  CategoryRule? _rule;

  /// Whether [category] is still the one [rule] chose.
  bool get filedByRule =>
      _rule != null &&
      !asInvestment &&
      category.trim().toLowerCase() == _rule!.category.trim().toLowerCase();

  /// How many accounts share the last four digits the message named. Above
  /// one, no account was picked, and the card says why.
  final int sameLast4Count;

  /// Set when this message was re-read as a credit card bill payment: a
  /// credit on the card (see [ParsedSms.asCardPayment]) or a bank debit
  /// towards one (see [ParsedSms.asBillPaymentFromBank]).
  final bool isCardPayment;

  /// Set when this merchant+amount has recurred monthly in the history, so the
  /// card can offer to create a recurring rule from it.
  final bool recurringSuggested;

  /// Whether the user accepted that offer — a monthly recurring rule is created
  /// alongside the transaction on import.
  bool createRecurring;

  SmsDraft({
    required this.parsed,
    required this.accountId,
    this.toAccountId,
    required this.category,
    String? description,
    String? paymentMode,
    this.selected = true,
    this.duplicateOf,
    this.recalledCategory,
    this.guessedCategory,
    this.sameLast4Count = 0,
    this.isCardPayment = false,
    this.asInvestment = false,
    this.asExpense = false,
    this.investmentType = Investment.defaultType,
    InvestmentSuggestion investmentSuggestion = InvestmentSuggestion.none,
    this.recurringSuggested = false,
    this.createRecurring = false,
  })  : description = description ?? parsed.description,
        paymentMode = paymentMode ?? parsed.paymentModeFor(null),
        _investmentSuggestion = investmentSuggestion;

  bool get isTransfer => parsed.isTransfer;

  /// A refund, saved as a negative expense against [category].
  bool get isRefund => parsed.isRefund;

  /// Whether the row is filed under spending categories: a debit, or a refund
  /// taking a debit back.
  bool get usesExpenseCategories =>
      parsed.isExpense || parsed.isRefund || (isTransfer && asExpense);

  /// Whether the user may record this transfer as spending: money sent to an
  /// account that isn't theirs. Not a card bill payment, which only settles
  /// what was already spent.
  bool get canBeExpense =>
      isTransfer && !isCardPayment && !parsed.readsLikeCardBill;

  /// Whether the row posts as a transfer between two of the user's accounts.
  bool get recordsTransfer => isTransfer && !asExpense && !asInvestment;

  /// Switches a transfer between moving money to another of the user's
  /// accounts and spending it, keeping the category in step.
  void setAsExpense(bool value) {
    asExpense = value;
    category = value ? 'Other' : 'Transfer';
  }

  /// Whether the user may reclassify this draft as an investment: money going
  /// out — a debit, or a bank-to-bank movement (a top-up of a trading or
  /// investment account reads like one). Not an incoming credit or a refund,
  /// and not a card bill payment, which only settles what was already spent.
  bool get canBeInvestment =>
      parsed.isExpense || (parsed.isTransfer && !isCardPayment);

  /// A transfer needs both ends to post correctly; without a destination it
  /// would debit the source and credit nothing. Not once it is being recorded
  /// as an investment, which has no destination account.
  bool get needsDestination => recordsTransfer && toAccountId == null;

  /// …and without a source it would credit the destination out of thin air —
  /// the case for a card bill payment, whose message names only the card.
  bool get needsSource => recordsTransfer && accountId == null;

  /// Whether the parsed amount is in a different currency from [account] (or
  /// the base currency, with no account), so it can't be saved as it stands.
  bool isForeignFor(Account? account) =>
      parsed.currency != (account?.symbol ?? CurrencyFormat.symbol);

  /// Whether this draft still needs its amount entered in [account]'s currency
  /// before it can be imported.
  bool needsAmountFor(Account? account) =>
      isForeignFor(account) && amountOverride == null;

  /// The amount to save, in the account's currency.
  int get amount => amountOverride ?? parsed.amount;

  /// Builds a draft with both accounts pre-resolved from the message, the
  /// category recalled from how this merchant was filed before (or guessed
  /// from its name), and a flag when [existing] already contains a matching
  /// hand-entered row. [claimed] collects the rows already matched to other
  /// drafts in the same scan, so one row isn't the duplicate of several.
  factory SmsDraft.from(
    ParsedSms parsed,
    List<Account> accounts, {
    List<Expense> existing = const [],
    CategoryMemory memory = const CategoryMemory.empty(),
    bool recurringSuggested = false,
    Set<Object>? claimed,
    Map<String, InvestmentHint> investmentMemory = const {},
    List<CategoryRule> rules = const [],
  }) {
    // Money arriving on a credit card that is neither a refund nor cashback
    // is the bill being paid. As income it would count the card bill as
    // earnings; as a transfer it clears what the card owes.
    final named = parsed.matchAccount(accounts);
    final paidIntoCard =
        parsed.couldBeCardPayment && named?.type == 'credit_card';
    // The bank's side of the same payment, often texted without the card's
    // number. A debit *on* a card is a purchase, whatever it says.
    final paidFromBank =
        parsed.isCardBillPayment && named?.type != 'credit_card';
    if (paidIntoCard) parsed = parsed.asCardPayment();
    if (paidFromBank) parsed = parsed.asBillPaymentFromBank();
    final cardPayment = paidIntoCard || paidFromBank;

    final account = parsed.matchAccount(accounts);
    final accountId = account?.id;
    final duplicate = SmsMatching.findDuplicate(parsed, accountId, existing,
        claimed: claimed);
    final remembered =
        parsed.isTransfer ? null : memory.categoryFor(parsed.description);
    final spending = parsed.isExpense || parsed.isRefund;
    final guessed = parsed.isTransfer || remembered != null || !spending
        ? null
        : MerchantCategories.guess(parsed.description);
    final draft = SmsDraft(
      parsed: parsed,
      accountId: accountId,
      toAccountId: parsed.matchToAccount(accounts)?.id ??
          (paidFromBank ? _onlyCreditCard(accounts)?.id : null),
      category: parsed.isTransfer
          ? 'Transfer'
          : (remembered ?? guessed ?? (spending ? 'Other' : 'Income')),
      paymentMode: parsed.paymentModeFor(account),
      recalledCategory: remembered,
      guessedCategory: guessed,
      sameLast4Count: parsed.accountsWithLast4(accounts),
      isCardPayment: cardPayment,
      selected: duplicate == null,
      duplicateOf: duplicate,
      recurringSuggested: recurringSuggested,
    );
    // Sent from one of your accounts to one that isn't — most often money to
    // family or a friend by IMPS/NEFT — is spending, not a move between your
    // own. Left switchable, in case the receiving account just isn't added.
    if (draft.canBeExpense &&
        draft.accountId != null &&
        draft.toAccountId == null) {
      draft.setAsExpense(true);
    }
    draft._suggestInvestment(investmentMemory);
    if (!draft.asInvestment) draft._applyRule(rules);
    // A foreign charge can't be saved until its amount is entered in the
    // account's currency, so it starts unticked rather than blocking Import.
    if (draft.needsAmountFor(account)) draft.selected = false;
    return draft;
  }

  /// Pre-sets the draft as an investment when this merchant was imported as
  /// one before (taking the same type and holding name), or — for a plain
  /// debit — when its name is a known investment platform. Left alone when the
  /// message matches a hand-entered expense, which says how the user files it.
  void _suggestInvestment(Map<String, InvestmentHint> memory) {
    if (!canBeInvestment || duplicateOf != null) return;
    final hint = memory[CategoryMemory.merchantKey(parsed.description)];
    if (hint != null) {
      asInvestment = true;
      investmentType = hint.type;
      if (hint.name.trim().isNotEmpty) description = hint.name;
      _investmentSuggestion = InvestmentSuggestion.remembered;
      return;
    }
    if (!parsed.isExpense) return;
    final guess = InvestmentMerchants.guessType(parsed.description);
    if (guess == null) return;
    asInvestment = true;
    investmentType = guess;
    _investmentSuggestion = InvestmentSuggestion.guessed;
  }

  /// Files the draft by the first of [rules] that matches its merchant: a
  /// spend (or a refund, or money sent to someone) against expense rules,
  /// money in against income rules. A transfer between your own accounts
  /// keeps its fixed category.
  void _applyRule(List<CategoryRule> rules) {
    if (rules.isEmpty || recordsTransfer) return;
    final type = usesExpenseCategories
        ? DbConstants.txExpense
        : (parsed.type == DbConstants.txIncome ? DbConstants.txIncome : null);
    if (type == null) return;
    final rule = CategoryRules.firstMatch(rules, parsed.description, type);
    if (rule == null) return;
    _rule = rule;
    category = rule.category;
  }

  /// The user's one credit card, when they have exactly one — the card a
  /// bill payment that names none must have paid. Null with none or several.
  static Account? _onlyCreditCard(List<Account> accounts) {
    final cards = accounts.where((a) => a.type == 'credit_card').toList();
    return cards.length == 1 ? cards.single : null;
  }

  Expense toExpense() => parsed.toExpense(
        accountId: accountId,
        category: category,
        toAccountId: toAccountId,
        description: description,
        amount: amount,
        paymentMode: paymentMode,
        asSpending: asExpense,
        note: filedByRule ? CategoryRules.noteWithTag(null, _rule!.tag) : null,
      );

  /// The draft as a contribution ready to insert into the investments ledger.
  /// The (possibly edited) description names the holding, the parsed amount and
  /// date carry over, and [investmentType] picks the instrument.
  Investment toInvestment() => Investment(
        name: description,
        amount: amount,
        date: parsed.date,
        type: investmentType,
        // The account the SMS debited: the purchase leaves that balance.
        accountId: accountId,
      );
}

/// How a merchant was last imported as an investment, remembered so its next
/// alert arrives set up the same way. See [SmsService.investmentMerchants].
class InvestmentHint {
  final String type;

  /// The holding name the contribution was saved under ("Nifty 50"); may be
  /// empty, in which case the message's own merchant name is kept.
  final String name;
  const InvestmentHint({required this.type, required this.name});
}

/// Why an SMS draft arrived pre-set as an investment.
enum InvestmentSuggestion { none, remembered, guessed }
