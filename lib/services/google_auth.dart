/// Permission to call Google APIs, shared by Drive backups and Gmail import.
library;

import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart'
    show
        AuthorizationRequestDetails,
        ClientAuthorizationTokensForScopesParameters,
        GoogleSignInPlatform;
import 'package:http/http.dart' as http;

import '../utils/app_logger.dart';

/// Access tokens for Google scopes, through Android's AuthorizationClient
/// rather than Google's sign-in — see [DriveStore] for why.
class GoogleAuth {
  GoogleAuth._();

  static Future<void>? _initialized;

  /// [GoogleSignIn.initialize] must run exactly once before any other call,
  /// whichever feature gets there first.
  static Future<void> ensureInitialized() =>
      _initialized ??= GoogleSignIn.instance
          .initialize()
          .catchError((Object e, StackTrace s) {
        // Let a later call try again rather than fail for the app's lifetime.
        _initialized = null;
        Error.throwWithStackTrace(e, s);
      });

  /// An access token for [scopes] in the account [email] (when known), or
  /// null when none can be had without [prompt]ing.
  ///
  /// The app-facing API only takes an email from a signed-in account, which
  /// this app never has, so this goes to the platform interface directly.
  static Future<String?> token(List<String> scopes,
      {required String? email, required bool prompt}) async {
    await ensureInitialized();
    final tokens = await GoogleSignInPlatform.instance
        .clientAuthorizationTokensForScopes(
            ClientAuthorizationTokensForScopesParameters(
                request: AuthorizationRequestDetails(
      scopes: scopes,
      userId: null,
      email: email,
      promptIfUnauthorized: prompt,
    )));
    return tokens?.accessToken;
  }

  /// Gives up [token]'s grant with Google and forgets it on the phone, so the
  /// next request asks again (and lets a different account be chosen).
  static Future<void> revoke(String token) async {
    final response = await http.post(
      Uri.parse('https://oauth2.googleapis.com/revoke'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'token': token},
    );
    // Forgotten on the phone either way, so the next request still asks.
    if (response.statusCode != 200) {
      AppLogger.error('Revoking Google access answered ${response.statusCode}');
    }
    await GoogleSignIn.instance.authorizationClient
        .clearAuthorizationToken(accessToken: token);
  }

  /// Forgets [token] on the phone without giving up the grant, for a token
  /// Google has refused. Android keeps handing out the same access token
  /// until it expires, so without this a token refused because access was
  /// taken back (or ran out) is offered again on every retry and the user is
  /// never asked to allow access again.
  static Future<void> forget(String token) async {
    try {
      await GoogleSignIn.instance.authorizationClient
          .clearAuthorizationToken(accessToken: token);
    } catch (e) {
      AppLogger.error('Forgetting a refused Google token failed', e);
    }
  }

  /// An HTTP client that sends [accessToken] with every request.
  static http.Client clientFor(String accessToken) =>
      _AuthClient({'Authorization': 'Bearer $accessToken'});
}

class _AuthClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _client = http.Client();

  _AuthClient(this._headers);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _client.send(request..headers.addAll(_headers));
}
