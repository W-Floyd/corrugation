import 'dart:convert';

import 'package:http/http.dart' as http;

import 'inventory.dart';

class UnauthorizedException implements Exception {
  @override
  String toString() => 'Not signed in';
}

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// How the server wants people to sign in.
class AuthConfig {
  const AuthConfig({this.enabled = false, this.usernames = false});

  factory AuthConfig.fromJson(Map<String, dynamic> json) => AuthConfig(
    enabled: json['enabled'] == true,
    usernames: json['allowLocalUsernameLogin'] == true,
  );

  final bool enabled;

  /// Whether a bare username is enough: a testing aid.
  final bool usernames;
}

/// Which kinds of match a search looks for.
class SearchKinds {
  const SearchKinds({
    this.text = true,
    this.meaning = true,
    this.photos = true,
    this.suggestions = true,
  });

  final bool text;
  final bool meaning;
  final bool photos;
  final bool suggestions;

  SearchKinds copyWith({
    bool? text,
    bool? meaning,
    bool? photos,
    bool? suggestions,
  }) => SearchKinds(
    text: text ?? this.text,
    meaning: meaning ?? this.meaning,
    photos: photos ?? this.photos,
    suggestions: suggestions ?? this.suggestions,
  );

  @override
  bool operator ==(Object other) =>
      other is SearchKinds &&
      other.text == text &&
      other.meaning == meaning &&
      other.photos == photos &&
      other.suggestions == suggestions;

  @override
  int get hashCode => Object.hash(text, meaning, photos, suggestions);
}

/// [partial] while the server is still indexing some of what was searched.
typedef SearchResult = ({List<Record> records, bool partial});

class Api {
  Api(
    this.server, {
    String? Function()? token,
    this.onUnauthorized,
    http.Client? client,
  }) : _token = token ?? (() => null),
       _client = client ?? http.Client();

  final Uri server;
  final String? Function() _token;
  final void Function()? onUnauthorized;
  final http.Client _client;

  void close() => _client.close();

  Map<String, String> get headers => {
    if (_token() case final token?) 'Authorization': 'Bearer $token',
  };

  Uri _uri(String path, [Map<String, String>? query]) =>
      server.replace(path: path, queryParameters: query);

  /// Needs [headers].
  Uri artifact(int id, {bool original = false}) =>
      _uri('/api/artifact/$id', original ? const {'original': 'true'} : null);

  Uri get liveUpdates => _uri(
    '/ws',
    _token() == null ? null : {'token': _token()!},
  ).replace(scheme: server.isScheme('https') ? 'wss' : 'ws');

  Future<List<Record>> allRecords() async =>
      _records(await _get('/api/records', {'global': 'true'}));

  /// Searches everything, or only what is somewhere [within] a record.
  Future<SearchResult> search(
    String query, {
    int? within,
    SearchKinds kinds = const SearchKinds(),
  }) async {
    final response = await _get('/api/records', {
      'search': query,
      ..._scope(within),
      if (kinds.photos) 'searchImage': 'true',
      if (kinds.meaning) 'searchTextEmbedded': 'true',
      if (kinds.text) 'searchTextSubstring': 'true',
      if (kinds.suggestions) 'searchSuggested': 'true',
    });
    return (records: _records(response), partial: response.statusCode == 207);
  }

  /// How much of what a search would cover has been indexed.
  Future<({int done, int total})> indexing({
    int? within,
    SearchKinds kinds = const SearchKinds(),
  }) async {
    final body = _object(
      await _get('/api/embeddings/search-progress', {
        ..._scope(within),
        if (kinds.photos) 'searchImage': 'true',
        if (kinds.meaning) 'searchTextEmbedded': 'true',
      }),
    );
    int count(String key) => [
      for (final kind in ['record', 'artifact'])
        ((body[kind] as Map?)?[key] as List?)?.length ?? 0,
    ].reduce((a, b) => a + b);
    final done = count('complete');
    return (done: done, total: done + count('pending'));
  }

  Future<AuthConfig> authConfig() async =>
      AuthConfig.fromJson(_object(await _get('/api/auth/config')));

  Future<String> username() async =>
      _object(await _get('/api/me'))['username'] as String? ?? '';

  /// Returns the token to use from then on.
  Future<String> signInAs(String username) async {
    final response = _check(
      await _client
          .post(
            _uri('/api/auth/local/login'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'username': username}),
          )
          .timeout(_timeout),
    );
    return _object(response)['username'] as String;
  }

  static const _timeout = Duration(seconds: 30);

  static Map<String, String> _scope(int? within) => within == null
      ? const {'global': 'true'}
      : {'id': '$within', 'childrenDepth': '-1'};

  Future<http.Response> _get(String path, [Map<String, String>? query]) async =>
      _check(
        await _client
            .get(_uri(path, query), headers: headers)
            .timeout(_timeout),
      );

  http.Response _check(http.Response response) {
    if (response.statusCode == 401) {
      onUnauthorized?.call();
      throw UnauthorizedException();
    }
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw ApiException(_problem(response));
    }
    return response;
  }

  static String _problem(http.Response response) {
    try {
      final body = _object(response);
      final parts = [body['title'], body['detail']].whereType<String>();
      if (parts.isNotEmpty) return parts.join(': ');
    } catch (_) {
      // Not the API's own error format, e.g. a proxy's page.
    }
    return 'HTTP ${response.statusCode}';
  }

  static Map<String, dynamic> _object(http.Response response) =>
      jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;

  static List<Record> _records(http.Response response) => [
    for (final r in jsonDecode(utf8.decode(response.bodyBytes)) as List? ?? [])
      Record.fromJson(r as Map<String, dynamic>),
  ];
}
