import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'upload_files.dart';
import 'uploads.dart';

enum SessionState { checking, unreachable, signedOut, ready }

/// Who is signed in to one server.
class Session extends ChangeNotifier {
  Session(
    this.server, {
    this._token,
    required this._saveToken,
    http.Client? client,
    UploadFiles? files,
  }) {
    api = Api(
      server,
      token: () => _token,
      onUnauthorized: _expire,
      client: client,
    );
    uploads = Uploads(api, files: files);
  }

  /// The server's normal address, which its token is kept under.
  final Uri server;

  /// Where it is being reached now.
  Uri get address => api.server;

  final Future<void> Function(String? token) _saveToken;
  late final Api api;

  /// Kept here to outlast having to sign in again.
  late final Uploads uploads;

  String? _token;
  String? get token => _token;

  SessionState state = SessionState.checking;
  AuthConfig config = const AuthConfig();
  String username = '';
  bool admin = false;
  String? error;
  bool _disposed = false;

  Future<void> start() async {
    if (_token != null) {
      _set(SessionState.ready);
      return identify();
    }
    _set(SessionState.checking);
    try {
      config = await api.authConfig();
      _set(config.enabled ? SessionState.signedOut : SessionState.ready);
    } catch (e) {
      error = '$e';
      _set(SessionState.unreachable);
    }
  }

  void useAddress(Uri address) {
    if (_disposed || address == this.address) return;
    api.server = address;
    state == SessionState.ready || state == SessionState.signedOut
        ? notifyListeners()
        : start();
  }

  Future<void> signIn(String token) async {
    _token = token;
    await _saveToken(token);
    await start();
  }

  Future<void> signOut() async {
    _token = null;
    username = '';
    admin = false;
    await _saveToken(null);
    await start();
  }

  void _expire() {
    if (_token != null || state == SessionState.ready) signOut();
  }

  /// Only for show, so failing is fine: Settings, which shows it, asks again.
  Future<void> identify() async {
    final token = _token;
    try {
      final me = await api.me();
      if (token != _token) return;
      username = me.username;
      admin = me.admin;
      _set(state);
    } catch (_) {}
  }

  void _set(SessionState state) {
    if (_disposed) return;
    this.state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    uploads.dispose();
    api.close();
    super.dispose();
  }
}
