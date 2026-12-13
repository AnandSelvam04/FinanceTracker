import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_logger.dart';
import 'email_alerts.dart';
import 'google_auth.dart';
import 'sms_service.dart';

/// A Gmail failure the user can act on, already worded for them.
class GmailException implements Exception {
  final String message;

  /// Whether the way forward is to allow Gmail access (again), so the
  /// review screen offers Connect Gmail rather than Try again.
  final bool needsAccess;
  const GmailException(this.message, {this.needsAccess = false});
  @override
  String toString() => message;
}

/// Reads bank alert emails from the user's Gmail, read-only.
///
/// The only file that talks to Gmail. Each alert comes back as a [RawSms]
/// holding just the sentence that carries the transaction (see
/// [EmailAlerts.alertText]), so the SMS pipeline — parsing, duplicate checks,
/// the review queue — handles it unchanged. Mail is fetched straight to the
/// phone and read there; nothing is sent anywhere else, and nothing is ever
/// changed in the mailbox.
class GmailService {
  GmailService._();

  static const scopes = [gmail.GmailApi.gmailReadonlyScope];

  static const _kAccountEmail = 'gmail_account_email';

  /// Gmail messages read this session, by id: the alert each holds, or null
  /// for one that isn't a transaction. Gmail never changes a message, so the
  /// shortcut's recount and a rescan don't download it again.
  static final Map<String, RawSms?> _read = {};

  /// Emails downloaded at once.
  static const _parallel = 8;

  /// How many read messages are kept before the ones outside the latest
  /// scan are let go.
  static const _maxRemembered = 2000;

  /// Whether the user has switched email import on in Settings. Mirrored from
  /// SettingsProvider, like [SmsService.enabled].
  static bool enabled = false;

  /// Set by tests to stand in for Gmail. Production leaves this null.
  static Future<List<RawSms>> Function({required DateTime since, DateTime? to})?
      mailboxOverride;

  /// Android only, as Google access is set up for the Android build alone
  /// (docs/GMAIL_SETUP.md).
  static bool get isSupported {
    if (mailboxOverride != null) return true;
    try {
      return Platform.isAndroid;
    } on UnsupportedError {
      return false;
    }
  }

  static Future<String?> _rememberedEmail() async =>
      (await SharedPreferences.getInstance()).getString(_kAccountEmail);

  static Future<String?> _token({required bool prompt}) async =>
      GoogleAuth.token(scopes, email: await _rememberedEmail(), prompt: prompt);

  /// The access token the latest [connect] used, so one Gmail refuses can be
  /// forgotten (see [GoogleAuth.forget]).
  static String? _lastToken;

  /// A Gmail client, asking the user to choose an account and allow read
  /// access when they have not yet. Null when they cancelled; throws
  /// [GmailException] when Google refused.
  static Future<gmail.GmailApi?> connect({bool prompt = true}) async {
    String? token;
    try {
      token = await _token(prompt: false);
      if (token == null && prompt) token = await _token(prompt: true);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      throw GmailException(messageFor(e.code, e.description));
    } on PlatformException catch (e) {
      throw GmailException(messageFor(null, '${e.code} ${e.message}'));
    }
    if (token == null) return null;
    _lastToken = token;
    final api = gmail.GmailApi(GoogleAuth.clientFor(token));
    await _rememberAccount(api);
    return api;
  }

  /// Whether Gmail can be read: access given now or before, asking for it
  /// when [prompt]. False when the user cancelled; throws [GmailException]
  /// when Google refused.
  static Future<bool> hasAccess({bool prompt = true}) async {
    if (mailboxOverride != null) return true;
    return await connect(prompt: prompt) != null;
  }

  static Future<void> _rememberAccount(gmail.GmailApi api) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_kAccountEmail) != null) return;
      final email = (await api.users.getProfile('me')).emailAddress;
      if (email != null) await prefs.setString(_kAccountEmail, email);
    } catch (e) {
      AppLogger.error('Could not read which account Gmail uses', e);
    }
  }

  /// The Gmail account alerts are read from, when access has been given.
  static Future<String?> accountEmail() => _rememberedEmail();

  /// Takes back the Gmail access, so the next import asks again (and can
  /// pick a different account).
  static Future<void> disconnect() async {
    SmsService.clearEmailCount();
    _read.clear();
    try {
      final token = await _token(prompt: false);
      if (token != null) await GoogleAuth.revoke(token);
    } catch (e) {
      AppLogger.error('Disconnecting from Gmail failed', e);
    }
    try {
      await (await SharedPreferences.getInstance()).remove(_kAccountEmail);
    } catch (e) {
      AppLogger.error('Could not forget the Gmail account', e);
    }
  }

  /// Alert emails received from [since] up to [to] (or now), newest first.
  /// Throws [GmailException] when Gmail can't be read.
  ///
  /// Emails whose stored ref is in [skipRefs] (already imported or
  /// dismissed) are not downloaded.
  static Future<List<RawSms>> fetch(
      {required DateTime since,
      DateTime? to,
      Set<String> skipRefs = const {}}) async {
    final override = mailboxOverride;
    if (override != null) return override(since: since, to: to);
    if (!isSupported || !enabled) return const [];

    final api = await connect(prompt: false);
    if (api == null) {
      throw const GmailException(
          'Gmail access has not been given yet, or has run out. Tap '
          'Connect Gmail to allow it.',
          needsAccess: true);
    }
    // Gmail's after:/before: take whole seconds since the epoch.
    final q = StringBuffer(EmailAlerts.query)
      ..write(' after:${since.millisecondsSinceEpoch ~/ 1000}');
    if (to != null) q.write(' before:${to.millisecondsSinceEpoch ~/ 1000 + 1}');

    try {
      final ids = <String>[];
      String? page;
      do {
        final list = await api.users.messages.list('me',
            q: q.toString(),
            maxResults: 100,
            pageToken: page,
            $fields: 'messages(id),nextPageToken');
        ids.addAll([
          for (final m in list.messages ?? const <gmail.Message>[])
            if (m.id != null) m.id!
        ]);
        page = list.nextPageToken;
      } while (page != null && ids.length < EmailAlerts.maxMessages);

      // Only emails not already dealt with are downloaded: one imported or
      // dismissed would be dropped by the scan anyway, and one read earlier
      // in this session is taken from [_read].
      final wanted = [
        for (final id in ids.take(EmailAlerts.maxMessages))
          if (!skipRefs.contains(EmailAlerts.refFor(id))) id
      ];
      final missing = [
        for (final id in wanted)
          if (!_read.containsKey(id)) id
      ];
      // A few at a time rather than one by one: a 30-day catch-up can be a
      // few hundred emails.
      for (var i = 0; i < missing.length; i += _parallel) {
        final batch = missing.skip(i).take(_parallel);
        final messages = await Future.wait([
          for (final id in batch)
            api.users.messages.get('me', id,
                format: 'full',
                $fields: 'id,internalDate,payload(headers,mimeType,body/data,'
                    'parts(mimeType,body/data,parts(mimeType,body/data,'
                    'parts(mimeType,body/data))))')
        ]);
        for (final m in messages) {
          if (m.id != null) _read[m.id!] = toRaw(m);
        }
      }
      if (_read.length > _maxRemembered) {
        _read.removeWhere((id, _) => !wanted.contains(id));
      }
      return [
        for (final id in wanted)
          if (_read[id] case final RawSms raw) raw
      ];
    } on gmail.DetailedApiRequestError catch (e) {
      AppLogger.error('Reading Gmail failed', e);
      if (e.status == 403 && _apiSwitchedOff(e)) {
        throw const GmailException(
            'The Gmail API is not switched on for this app\'s Google Cloud '
            'project. See docs/GMAIL_SETUP.md.');
      }
      if (e.status == 401 || e.status == 403) {
        // Without this the phone offers the same refused token on every
        // retry, and Connect Gmail never gets as far as asking.
        final refused = _lastToken;
        if (refused != null) await GoogleAuth.forget(refused);
        _lastToken = null;
        throw const GmailException(
            'Gmail refused access. Tap Connect Gmail to allow it again.',
            needsAccess: true);
      }
      if (e.status == 429) {
        throw const GmailException(
            'Gmail is asking the app to slow down. Wait a minute and try '
            'again.');
      }
      throw GmailException('Gmail could not be read (${e.status}).');
    } on SocketException {
      throw _unreachable;
    } on http.ClientException {
      // A dropped connection that isn't a SocketException.
      throw _unreachable;
    } on TlsException {
      throw _unreachable;
    } on TimeoutException {
      throw _unreachable;
    }
  }

  static const _unreachable = GmailException(
      'Could not reach Gmail. Check your connection and try again.');

  /// Whether [e] says the Gmail API is off for the Cloud project, which
  /// Google words as "Gmail API has not been used in project … or it is
  /// disabled" (reason accessNotConfigured / SERVICE_DISABLED).
  static bool _apiSwitchedOff(gmail.DetailedApiRequestError e) {
    final text = [
      e.message,
      for (final d in e.errors) ...[d.reason, d.message],
    ].whereType<String>().join(' ').toLowerCase();
    return text.contains('not been used') ||
        text.contains('accessnotconfigured') ||
        text.contains('service_disabled') ||
        text.contains('is disabled');
  }

  /// The alert in [message] as a [RawSms], or null when no part of it reads
  /// as a transaction.
  static RawSms? toRaw(gmail.Message message) {
    final id = message.id;
    final payload = message.payload;
    if (id == null || payload == null) return null;
    final from = payload.headers
            ?.firstWhere((h) => h.name?.toLowerCase() == 'from',
                orElse: gmail.MessagePartHeader.new)
            .value ??
        '';
    final sender = EmailAlerts.senderFor(from);
    final text = _textOf(payload);
    if (text == null) return null;
    final alert = EmailAlerts.alertText(text, sender: sender);
    if (alert == null) return null;
    final ms = int.tryParse(message.internalDate ?? '');
    return RawSms(
      sender: sender,
      body: alert,
      receivedAt:
          ms == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(ms),
      ref: EmailAlerts.refFor(id),
    );
  }

  /// The plain text of [part]: its text/plain body when there is one, else
  /// its HTML with the markup taken out.
  static String? _textOf(gmail.MessagePart part) {
    String? plain;
    String? html;
    void walk(gmail.MessagePart p) {
      final type = (p.mimeType ?? '').toLowerCase();
      final data = p.body?.data;
      if (data != null && data.isNotEmpty) {
        if (type == 'text/plain') plain ??= _decode(data);
        if (type == 'text/html') html ??= _decode(data);
      }
      for (final child in p.parts ?? const <gmail.MessagePart>[]) {
        walk(child);
      }
    }

    walk(part);
    // Many banks send a plain part that only says "view this in HTML".
    if (plain != null && EmailAlerts.alertText(plain!, sender: 'X') != null) {
      return plain;
    }
    if (html != null) return EmailAlerts.plainText(html!);
    return plain;
  }

  static String _decode(String data) {
    try {
      return utf8.decode(base64Url.decode(base64Url.normalize(data)),
          allowMalformed: true);
    } catch (_) {
      return '';
    }
  }

  /// Translates a Google refusal into words the user can act on.
  static String messageFor(GoogleSignInExceptionCode? code, String? detail) {
    final text = (detail ?? '').toLowerCase();
    if (text.contains('apiexception: 10') ||
        text.contains('developer_error') ||
        code == GoogleSignInExceptionCode.clientConfigurationError ||
        code == GoogleSignInExceptionCode.providerConfigurationError) {
      return 'Google rejected the request: Gmail access is not set up for '
          'this build. It needs a one-time Google Cloud setup; see '
          'docs/GMAIL_SETUP.md.';
    }
    if (text.contains('network')) {
      return 'Could not reach Google. Check your connection and try again.';
    }
    return 'Google refused Gmail access (${code?.name ?? detail}).';
  }
}
