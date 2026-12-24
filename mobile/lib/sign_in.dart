import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

class SignInException implements Exception {
  SignInException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One OIDC (PKCE) sign-in through the phone's browser, where passkeys work; a webview can't use
/// them.
class SignIn {
  SignIn._(this._clientId, this._tokenEndpoint, this._authorizationEndpoint);

  /// Must be registered with the sign-in provider.
  static const redirectUri = 'space.notmy.corrugation:/callback';

  final String _clientId;
  final Uri _tokenEndpoint;
  final Uri _authorizationEndpoint;
  final String _verifier = _random(32);
  final String _state = _random(16);

  static String _random(int bytes) {
    final random = Random.secure();
    return _base64Url([for (var i = 0; i < bytes; i++) random.nextInt(256)]);
  }

  static String _base64Url(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static Future<SignIn> start(Uri server, {http.Client? client}) async {
    final uri = server.replace(path: '/api/auth/config');
    final response = await (client?.get(uri) ?? http.get(uri)).timeout(
      const Duration(seconds: 15),
    );
    if (response.statusCode != 200) {
      throw SignInException('server answered HTTP ${response.statusCode}');
    }
    final config = jsonDecode(response.body) as Map<String, dynamic>;
    final values = [
      for (final k in ['clientId', 'tokenEndpoint', 'authorizationEndpoint'])
        config[k] as String? ?? '',
    ];
    if (values.contains('')) {
      throw SignInException('the server has no sign-in provider');
    }
    return SignIn._(values[0], Uri.parse(values[1]), Uri.parse(values[2]));
  }

  Uri get authorizationUrl => _authorizationEndpoint.replace(
    queryParameters: {
      ..._authorizationEndpoint.queryParameters,
      'response_type': 'code',
      'client_id': _clientId,
      'redirect_uri': redirectUri,
      'scope': 'openid profile email',
      'state': _state,
      'code_challenge': _base64Url(
        sha256.convert(ascii.encode(_verifier)).bytes,
      ),
      'code_challenge_method': 'S256',
    },
  );

  static bool isCallback(Uri uri) =>
      uri.scheme == 'space.notmy.corrugation' && uri.path == '/callback';

  /// Whether [callback] answers this attempt, not a stale or forged one.
  bool owns(Uri callback) =>
      isCallback(callback) && callback.queryParameters['state'] == _state;

  /// Trades the code in [callback] for the token the site would have stored.
  Future<String> finish(Uri callback, {http.Client? client}) async {
    if (!owns(callback)) throw SignInException('unexpected sign-in response');
    final query = callback.queryParameters;
    final code = query['code'];
    if (code == null) {
      throw SignInException(
        query['error_description'] ?? query['error'] ?? 'no code returned',
      );
    }
    final post = client?.post ?? http.post;
    final response = await post(
      _tokenEndpoint,
      body: {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirectUri,
        'client_id': _clientId,
        'code_verifier': _verifier,
      },
    ).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw SignInException('provider answered HTTP ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    // Same preference as the site's auth store.
    final token = body['access_token'] ?? body['id_token'];
    if (token is! String || token.isEmpty) {
      throw SignInException('no token returned');
    }
    return token;
  }
}
