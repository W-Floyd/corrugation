import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'inventory.dart';
import 'label_drawing.dart';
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

/// What a suggestion is made from: a photo ('artifact'), with the others of the same record, or what
/// is in a record ('record').
typedef SuggestionSource = ({String kind, int id});

SuggestionSource fromPhoto(int photo) => (kind: 'artifact', id: photo);
SuggestionSource fromContents(int record) => (kind: 'record', id: record);

/// Where the server is at with a [Suggestion]. While it is [pending], or if it [failed], an older one
/// may still be [found]. None is if there is nothing to suggest from.
typedef SuggestionStatus = ({Suggestion? found, bool pending, String? failed});

/// One of [sheets]. The warnings are of what may not print or scan well on any.
typedef LabelPreview = ({
  LabelDrawing drawing,
  int sheet,
  int sheets,
  List<String> warnings,
});

/// The sheet labels are printed on. Sizes are in points.
class LabelSheet {
  LabelSheet.fromJson(Map<String, dynamic> json)
    : columns = json['columns'] as int,
      rows = json['rows'] as int,
      byColumn = json['byColumn'] as bool,
      label = _size(json, 'label'),
      page = _size(json, 'page'),
      gap = Offset(
        (json['columnGap'] as num? ?? 0).toDouble(),
        (json['rowGap'] as num? ?? 0).toDouble(),
      ),
      corner = (json['corner'] as num? ?? 0).toDouble(),
      _origin = switch ((json['left'], json['top'])) {
        (final num left, final num top) => Offset(
          left.toDouble(),
          top.toDouble(),
        ),
        _ => null,
      };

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

  /// Between labels, across and down.
  final Offset gap;

  /// The radius of a label's corners.
  final double corner;
  final Offset? _origin;

  /// From the start of one label to that of the next, across and down.
  Offset get pitch => Offset(label.width + gap.dx, label.height + gap.dy);

  /// The top left of the first label. Older servers don't say, but centre them.
  Offset get origin =>
      _origin ??
      Offset(
        (page.width + gap.dx - columns * pitch.dx) / 2,
        (page.height + gap.dy - rows * pitch.dy) / 2,
      );

  int get cells => columns * rows;

  /// The number, from 1, of the cell at a place counted from 0.
  int cell(int column, int row) =>
      1 + (byColumn ? column * rows + row : row * columns + column);
}

/// The server's queues of AI work, by what their paths call them.
enum JobKind {
  indexing('embeddings'),
  suggestions('suggestions');

  const JobKind(this.path);
  final String path;
}

/// A piece of AI work: indexing a record or a photo for search, or suggesting text for a photo
/// or a name for a record from what is in it.
class Job {
  Job.fromJson(JobKind kind, Map<String, dynamic> json)
    : id = json['id'] as int,
      status = json['status'] as String,
      error = json['errorMsg'] as String? ?? '',
      model =
          json[kind == JobKind.indexing ? 'embedModel' : 'ollamaModel']
              as String,
      username = json['username'] as String? ?? '',
      took = switch (json['durationMs']) {
        final int ms => Duration(milliseconds: ms),
        _ => null,
      },
      record = json['jobType'] == 'record'
          ? json['targetID'] as int
          : json['recordID'] as int?,
      photo = json['jobType'] == 'record'
          ? null
          : switch ((json['artifactID'] ?? json['targetID']) as int) {
              0 => null,
              final photo => photo,
            };

  final int id;

  /// pending, processing, done or failed.
  final String status;
  final String error;
  final String model;
  final String username;
  final Duration? took;

  /// Not known for the indexing of a photo.
  final int? record;

  /// Null for work on a record itself.
  final int? photo;
}

/// Lets a program act as the user who made it. The key itself is only known when made.
class ApiKey {
  ApiKey.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      name = json['name'] as String,
      hint = json['hint'] as String,
      readOnly = json['readOnly'] as bool,
      created = DateTime.parse(json['createdAt'] as String),
      lastUsed = DateTime.tryParse(json['lastUsedAt'] as String? ?? '');

  final int id;
  final String name;

  /// How it starts.
  final String hint;
  final bool readOnly;
  final DateTime created;
  final DateTime? lastUsed;
}

typedef Account = ({String username, bool admin});

/// AI work that can be asked for on all that is missing it, by what the paths call it.
enum Backfill {
  records('records', 'records'),
  photos('artifacts', 'artifacts'),
  suggestions('suggestions', 'suggestions'),
  oldIndex('legacy-embeddings', 'legacyEmbeddings');

  const Backfill(this.path, this.count);
  final String path;
  final String count;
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

  Future<Record> record(int id) async =>
      Record.fromJson(_object(await _get('/api/record/$id')));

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

  /// A `suggestion_progress` message follows while it is pending.
  Future<SuggestionStatus> suggestion(SuggestionSource source) async {
    final body = _object(
      await _get('/api/${source.kind}/${source.id}/suggestion'),
    );
    final status = body['status'];
    final failed = status == 'failed';
    return (
      found: status == 'ready' || body['name'] != null
          ? Suggestion.fromJson(body)
          : null,
      pending: status == 'pending' || status == 'stale',
      failed: failed ? body['error'] as String? ?? 'Unknown error' : null,
    );
  }

  /// Has the server try again after it failed.
  Future<void> retrySuggestion(SuggestionSource source) =>
      _send('POST', '/api/${source.kind}/${source.id}/suggestion');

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
      await _send(
        'POST',
        '/api/labels',
        _labels(labels, site, repeat, skip, outline),
      ),
    );
    return (
      pdf: base64Decode(body['pdf'] as String),
      warnings: (body['warnings'] as List).cast<String>(),
    );
  }

  /// What [renderLabels] puts on a sheet, from 1, or on the last if there are fewer.
  Future<LabelPreview> drawLabels(
    List<Label> labels, {
    required String site,
    int repeat = 1,
    Set<int> skip = const {},
    bool outline = false,
    int sheet = 1,
  }) async {
    final body = _object(
      await _send(
        'POST',
        '/api/labels/drawing',
        _labels(labels, site, repeat, skip, outline),
        null,
        {'sheet': '$sheet'},
      ),
    );
    return (
      drawing: LabelDrawing.fromJson(body['drawing'] as Map<String, dynamic>),
      sheet: body['sheet'] as int,
      sheets: body['sheets'] as int,
      warnings: (body['warnings'] as List).cast<String>(),
    );
  }

  static Map<String, Object?> _labels(
    List<Label> labels,
    String site,
    int repeat,
    Set<int> skip,
    bool outline,
  ) => {
    'site': site,
    'labels': [
      for (final l in labels) {'code': l.code, 'text': ?l.text},
    ],
    'repeat': repeat,
    'skip': skip.join(','),
    'outline': outline,
  };

  /// What everyone gets where [userConfig] says nothing.
  Future<Map<String, dynamic>> serverConfig() async =>
      _object(await _get('/api/config/global'))..remove(r'$schema');

  /// Changes only what [changes] has. For admins.
  Future<void> saveServerConfig(Map<String, Object?> changes) async => _send(
    'PUT',
    '/api/config/global',
    // The server takes only all of it, and others may have changed the rest.
    {...await serverConfig(), ...changes}
      ..removeWhere((_, value) => value == null),
  );

  /// How much is missing each. For admins.
  Future<Map<Backfill, int>> missing() async {
    final body = _object(await _get('/api/backfill/preview'));
    return {for (final b in Backfill.values) b: body[b.count] as int};
  }

  /// Only starts it. For admins.
  Future<void> backfill(Backfill what) =>
      _send('POST', '/api/backfill/${what.path}');

  /// Only starts it: the server says `ollama_pull_complete:` or `ollama_pull_failed:` and the
  /// model's name to all.
  Future<void> downloadModel(String model) =>
      _send('POST', '/api/ollama/pull', {'model': model});

  /// For admins.
  Future<List<Account>> users() async => [
    for (final u in _list(await _get('/api/users')))
      // The nameless one stands for everyone while sign-in is off.
      if (u['username'] != '')
        (username: u['username'] as String, admin: u['isAdmin'] as bool),
  ];

  /// For admins, who can't remove themselves.
  Future<void> setAdmin(String username, bool admin) => _send(
    'PUT',
    '/api/users/${Uri.encodeComponent(username)}/admin',
    {'isAdmin': admin},
  );

  Future<List<ApiKey>> keys() async => [
    for (final k in _list(await _get('/api/apikeys'))) ApiKey.fromJson(k),
  ];

  /// Returns the key, which the server doesn't keep.
  Future<String> createKey(String name, {required bool readOnly}) async =>
      _object(
            await _send('POST', '/api/apikeys', {
              'name': name,
              'readOnly': readOnly,
            }),
          )['token']
          as String;

  Future<void> revokeKey(int id) => _send('DELETE', '/api/apikeys/$id');

  /// Holds only what the user has set for themselves.
  Future<Map<String, dynamic>> userConfig() async =>
      _object(await _get('/api/config/user'))..remove(r'$schema');

  /// Replaces all of it: what [config] leaves out goes back to the server's.
  Future<void> saveUserConfig(Map<String, Object?> config) =>
      _send('PUT', '/api/config/user', config);

  /// The names of the codes the server can read in photos, by their ID.
  Future<Map<String, String>> codeFormats() async => {
    for (final f
        in _object(await _get('/api/capabilities'))['barcodeFormats'] as List)
      f['value'] as String: f['label'] as String,
  };

  /// The models at the server's own AI address.
  Future<List<String>> aiModels() async =>
      (jsonDecode((await _get('/api/ollama/models')).body) as List)
          .cast<String>();

  /// Forgets what searches by meaning and by photo know of the user's items.
  Future<void> clearIndex() => _send('DELETE', '/api/embeddings/user');

  /// The user's jobs, or for an admin [all] users', the active ones first.
  Future<({List<Job> jobs, int total})> jobs(
    JobKind kind, {
    String? status,
    bool all = false,
    int limit = 50,
  }) async {
    final body = _object(
      await _get('/api/${kind.path}/jobs', {
        'status': ?status,
        if (all) 'all': 'true',
        'limit': '$limit',
      }),
    );
    return (
      jobs: [
        for (final j in body['jobs'] as List? ?? [])
          Job.fromJson(kind, j as Map<String, dynamic>),
      ],
      total: body['total'] as int,
    );
  }

  /// Works only while it is pending.
  Future<void> cancelJob(JobKind kind, int id) =>
      _send('DELETE', '/api/${kind.path}/jobs/$id');

  Future<void> clearJobs(JobKind kind, String status, {bool all = false}) =>
      _send('DELETE', '/api/${kind.path}/jobs', null, null, {
        'status': status,
        if (all) 'all': 'true',
      });

  /// Requeues everyone's jobs that say they are being worked on but aren't. For admins.
  Future<void> resetJobs(JobKind kind) =>
      _send('POST', '/api/${kind.path}/jobs/reset');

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

  Future<Account> me() async {
    final body = _object(await _get('/api/me'));
    return (
      username: body['username'] as String? ?? '',
      admin: body['isAdmin'] == true,
    );
  }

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
    String? type,
    Map<String, String>? query,
  ]) async {
    final request = http.Request(method, _uri(path, query))
      ..headers.addAll(headers);
    if (body != null) {
      request
        ..headers['Content-Type'] = type ?? 'application/json'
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

  static List<Map<String, dynamic>> _list(http.Response response) =>
      (jsonDecode(utf8.decode(response.bodyBytes)) as List? ?? [])
          .cast<Map<String, dynamic>>();

  static List<Record> _records(http.Response response) => [
    for (final r in jsonDecode(utf8.decode(response.bodyBytes)) as List? ?? [])
      Record.fromJson(r as Map<String, dynamic>),
  ];
}
