import 'sms_import.dart';

/// Turning a bank's alert email into the text [SmsImport] reads.
///
/// An alert email says what its SMS says — "Rs.499.00 debited from A/c
/// XX1234 to VPA swiggy@ybl on 08-12-26" — wrapped in HTML, a greeting and
/// a footer. The footer is the trouble: "never share your OTP or password"
/// and "click here" are exactly what the parser rejects as not-a-transaction.
/// So the sentence that carries the transaction is cut out first
/// ([alertText]), and only that is parsed. Nothing here touches the network,
/// so all of it is unit-tested; [GmailService] does the fetching.
class EmailAlerts {
  EmailAlerts._();

  /// What the Gmail search asks for: mail that reads like a transaction
  /// alert, without promotions and social mail. Broad on purpose — the
  /// parser decides what is really a transaction.
  static const query = '{debited credited spent withdrawn "transaction alert" '
      '"has been used" "txn" "a/c" "card ending" "UPI"} '
      '-category:promotions -category:social';

  /// The most messages one scan reads, newest first, so a 30-day catch-up
  /// on a busy inbox stays a few seconds of work.
  static const maxMessages = 300;

  static const _refPrefix = 'email:gmail:';

  /// The stored id of the Gmail message [messageId]. Gmail's ids never
  /// change, so a rescan recognises a message already imported or dismissed.
  static String refFor(String messageId) => '$_refPrefix$messageId';

  /// Whether [ref] marks a transaction imported from an email.
  static bool isEmailRef(String? ref) => ref?.startsWith('email:') ?? false;

  /// Parts of a domain that never name the bank ("alerts.hdfcbank.net" →
  /// "hdfcbank").
  static const _genericLabels = {
    'com', 'net', 'org', 'in', 'co', 'bank', 'info', 'biz', 'io', 'app', //
    'mail', 'email', 'alerts', 'alert', 'mailer', 'notify', 'notification',
    'notifications', 'noreply', 'no-reply', 'service', 'services',
  };

  /// A sender id in the shape of an SMS header ("HDFCBANK-EMAIL") for the
  /// From line [from] (`HDFC Bank <alerts@hdfcbank.net>`), so the parser's
  /// fallback name for a merchant-less alert is the bank's.
  static String senderFor(String from) {
    final angled = RegExp(r'<([^>]+)>').firstMatch(from)?.group(1);
    final address = (angled ?? from).trim().toLowerCase();
    final at = address.lastIndexOf('@');
    final domain = at < 0 ? address : address.substring(at + 1);
    final labels = domain
        .split('.')
        .where((l) => l.isNotEmpty && !_genericLabels.contains(l))
        .toList();
    final name = labels.isEmpty
        ? domain.replaceAll('.', '')
        : labels.last.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return '${name.isEmpty ? 'EMAIL' : name.toUpperCase()}-EMAIL';
  }

  static const _entities = {
    'nbsp': ' ', 'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', //
    'apos': "'", 'rupee': '₹', 'ndash': '–', 'mdash': '—',
  };

  /// The readable text of an HTML email, one block (paragraph, table row,
  /// line break) per line.
  static String plainText(String html) {
    var s = html
        .replaceAll(
            RegExp(r'<(head|style|script|title)\b[^>]*>.*?</\1\s*>',
                caseSensitive: false, dotAll: true),
            ' ')
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ')
        .replaceAll(
            RegExp(r'<\s*(br|/p|/div|/tr|/li|/h[1-6]|/table)\b[^>]*>',
                caseSensitive: false),
            '\n')
        .replaceAll(RegExp(r'</t[dh]\s*>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), ' ');
    s = s.replaceAllMapped(
        RegExp(r'&(#x[0-9a-f]+|#\d+|[a-z]+);', caseSensitive: false), (m) {
      final code = m.group(1)!.toLowerCase();
      if (code.startsWith('#x')) {
        return String.fromCharCode(int.parse(code.substring(2), radix: 16));
      }
      if (code.startsWith('#')) {
        return String.fromCharCode(int.parse(code.substring(1)));
      }
      return _entities[code] ?? m.group(0)!;
    });
    return _tidyLines(s);
  }

  /// Collapses runs of spaces in each line and drops empty lines.
  static String _tidyLines(String text) => text
      .split(RegExp(r'\r?\n'))
      .map((l) => l.replaceAll(RegExp(r'[ \t ]+'), ' ').trim())
      .where((l) => l.isNotEmpty)
      .join('\n');

  /// How many lines an alert's facts may be spread over: a table that puts
  /// amount, merchant, card and date on rows of their own.
  static const _maxLines = 6;

  /// Only the top of an email holds the alert; the rest is footer.
  static const _scanLines = 60;

  /// The part of [text] (an email's plain text) that reads as a transaction,
  /// or null when none does.
  ///
  /// Tries runs of up to [_maxLines] consecutive lines from the top, widest
  /// first, and keeps the first run [SmsImport] accepts: wide enough to take
  /// in a table's rows, stopping short of a footer that would make the
  /// parser reject the whole message.
  ///
  /// Many banks write the alert and the safety footer ("never share your
  /// OTP", "click here to report") in one paragraph, so no run of whole lines
  /// passes. When none does, the lines are cut into sentences and the same
  /// search runs over those.
  static String? alertText(String text, {required String sender}) {
    final lines = _tidyLines(text).split('\n').take(_scanLines).toList();
    return _firstAccepted(lines, sender) ??
        _firstAccepted([for (final l in lines) ..._sentencesOf(l)], sender);
  }

  /// A sentence ends at ".", "!" or "?" followed by a space and a capital
  /// letter, so "Rs. 500", "500.00" and "A/c no. XX1234" stay whole.
  static final _sentenceEnd = RegExp(r'(?<=[.!?])\s+(?=[A-Z])');

  static Iterable<String> _sentencesOf(String line) =>
      line.split(_sentenceEnd).map((s) => s.trim()).where((s) => s.isNotEmpty);

  /// The first run of up to [_maxLines] consecutive [lines] that [SmsImport]
  /// reads as a transaction, widest first from the top.
  static String? _firstAccepted(List<String> lines, String sender) {
    final at = DateTime(2000);
    for (var start = 0; start < lines.length; start++) {
      final widest =
          (lines.length - start) < _maxLines ? lines.length - start : _maxLines;
      for (var n = widest; n >= 1; n--) {
        final window = lines.sublist(start, start + n).join(' ');
        if (SmsImport.parse(sender: sender, body: window, receivedAt: at) !=
            null) {
          return window;
        }
      }
    }
    return null;
  }
}
