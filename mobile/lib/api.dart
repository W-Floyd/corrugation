import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'inventory.dart';
import 'label_list.dart';

class UnauthorizedException implements Exception {
  @override
  String toString() => 'Not signed in';
}

class ApiException implements Exception {
  ApiException(this.message, {this.status});
  final String message;
  final int? status;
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

/// What the server's AI makes of a photo.
class Suggestion {
  const Suggestion({this.title = '', this.description = '', this.quantity});

  factory Suggestion.fromJson(Map<String, dynamic> json) => Suggestion(
    title: (json['name'] as String? ?? '').trim(),
    description: (json['description'] as String? ?? '').trim(),
    quantity: json['quantity'] as int?,
  );

  final String title;
  final String description;
  final int? quantity;
}

/// The sheet labels are printed on. Sizes are in points.
class LabelSheet {
  LabelSheet.fromJson(Map<String, dynamic> json)
    : columns = json['columns'] as int,
      rows = json['rows'] as int,
      byColumn = json['byColumn'] as bool,
      label = _size(json, 'label'),
      page = _size(json, 'page');

  static Size _size(Map<String, dynamic> json, String of) => Size(
    (json['${of}Width'] as num).toDouble(),
    (json['${of}Height'] as num).toDouble(),
  );

  final int columns;
  final int rows;

  /// Labels run down each column in turn, not along each row.
  final bool byColumn;
  final Size label;
  final Size page;

  int get cells => columns * rows;

  /// The number, from 1, of the cell at a place counted from 0.
  int cell(int column, int row) =>
      1 + (byColumn ? column * rows + row : row * columns + column);
}

class Api {
  Api(
    this.server, {
    String? Function()? token,
    this.onUnauthorized,
    http.Client? client,
  }) : _token = token ?? (() => null),
       _client = client ?? http.Client();

  /// May change, when the same server is reached another way.
  Uri server;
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

  /// The preview of a photo.
  Future<Uint8List> photo(int id) async =>
      (await _get('/api/artifact/$id')).bodyBytes;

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

  /// Records with photos like [photo].
  Future<SearchResult> searchByPhoto(Uint8List photo) async {
    final response = await _upload('/api/search/image', photo, 'photo.png');
    return (records: _records(response), partial: response.statusCode == 207);
  }

  /// Records with photos like those of record [id].
  Future<SearchResult> similarTo(int id) async {
    final response = await _get('/api/record/$id/similar');
    return (records: _records(response), partial: response.statusCode == 207);
  }

  /// Returns the new record's ID.
  Future<int> create(RecordFields fields, {List<int> photos = const []}) async {
    final response = await _send('POST', '/api/record', {
      ...fields.toJson(),
      if (photos.isNotEmpty) 'Artifacts': photos,
    });
    return _object(response)['ID'] as int;
  }

  /// Replaces all of [fields], blanks included.
  Future<void> update(int id, RecordFields fields) =>
      _send('PUT', '/api/record/$id', fields.toJson());

  /// Moves a record into [parent]; 0 is the top level.
  Future<void> move(int id, int parent) => _patch(id, {'ParentID': parent});

  /// Sets which photos a record has. The server ignores an empty list.
  Future<void> setPhotos(int id, List<int> photos) =>
      _patch(id, {'Artifacts': photos});

  /// Its photos go too; what is inside moves up to its container.
  Future<void> delete(int id) => _send('DELETE', '/api/record/$id');

  Future<void> deletePhoto(int id) async {
    try {
      await _send('DELETE', '/api/artifact/$id');
    } on ApiException catch (e) {
      // Already gone, as when a half-finished save is retried.
      if (e.status != 404) rethrow;
    }
  }

  /// Returns its artifact ID. It belongs to no record yet.
  Future<int> uploadPhoto(Uint8List photo, String name, {String? type}) async =>
      jsonDecode((await _upload('/api/artifact', photo, name, type: type)).body)
          as int;

  /// The lowest number not in use as a reference number, except by [excluding].
  Future<int> nextRef({int? excluding}) async =>
      jsonDecode(
            (await _get('/api/records/nextref', {
              if (excluding != null) 'excludeIDs': '$excluding',
            })).body,
          )
          as int;

  /// Null while the server is still working on it, which `suggestion_progress` follows.
  Future<Suggestion?> suggestion(int photo) async {
    final body = _object(await _get('/api/artifact/$photo/suggestion'));
    return body['status'] == 'ready' ? Suggestion.fromJson(body) : null;
  }

  /// For a photo not uploaded yet.
  Future<Suggestion> suggest(
    Uint8List photo,
    String name, {
    String? type,
  }) async => Suggestion.fromJson(
    _object(await _upload('/api/suggest', photo, name, type: type)),
  );

  Future<LabelSheet> labelSheet() async =>
      LabelSheet.fromJson(_object(await _get('/api/labels/sheet')));

  /// The warnings are of what may not print or scan well.
  Future<({Uint8List pdf, List<String> warnings})> renderLabels(
    List<Label> labels, {
    required String site,
    int repeat = 1,
    Set<int> skip = const {},
    bool outline = false,
  }) async {
    final body = _object(
      await _send('POST', '/api/labels', {
        'site': site,
        'labels': [
          for (final l in labels) {'code': l.code, 'text': ?l.text},
        ],
        'repeat': repeat,
        'skip': skip.join(','),
        'outline': outline,
      }),
    );
    return (
      pdf: base64Decode(body['pdf'] as String),
      warnings: (body['warnings'] as List).cast<String>(),
    );
  }

  /// Whether a Corrugation server is at [address]. It isn't sent the token.
  Future<bool> answersAt(Uri address) async {
    try {
      final response = await _client
          .get(address.replace(path: '/api/auth/config'))
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200 &&
          _object(response).containsKey('enabled');
    } catch (_) {
      return false;
    }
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

  /// Photos are large, and AI is slow.
  static const _uploadTimeout = Duration(minutes: 3);

  static Map<String, String> _scope(int? within) => within == null
      ? const {'global': 'true'}
      : {'id': '$within', 'childrenDepth': '-1'};

  Future<http.Response> _get(String path, [Map<String, String>? query]) async =>
      _check(
        await _client
            .get(_uri(path, query), headers: headers)
            .timeout(_timeout),
      );

  Future<http.Response> _patch(int id, Map<String, Object?> changes) => _send(
    'PATCH',
    '/api/record/$id',
    changes,
    'application/merge-patch+json',
  );

  Future<http.Response> _send(
    String method,
    String path, [
    Map<String, Object?>? body,
    String type = 'application/json',
  ]) async {
    final request = http.Request(method, _uri(path))..headers.addAll(headers);
    if (body != null) {
      request
        ..headers['Content-Type'] = type
        ..body = jsonEncode(body);
    }
    return _check(
      await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_timeout),
    );
  }

  Future<http.Response> _upload(
    String path,
    Uint8List photo,
    String name, {
    String? type,
  }) async {
    final request = http.MultipartRequest('POST', _uri(path))
      ..headers.addAll(headers)
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          photo,
          filename: name,
          contentType: MediaType.parse(type ?? _typeOf(name)),
        ),
      );
    return _check(
      await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_uploadTimeout),
    );
  }

  static String _typeOf(String name) =>
      switch (name.split('.').last.toLowerCase()) {
        final e && ('png' || 'webp' || 'heic' || 'gif') => 'image/$e',
        _ => 'image/jpeg',
      };

  http.Response _check(http.Response response) {
    if (response.statusCode == 401) {
      onUnauthorized?.call();
      throw UnauthorizedException();
    }
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw ApiException(_problem(response), status: response.statusCode);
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
