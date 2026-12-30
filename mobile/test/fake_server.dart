import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:corrugation/app_router.dart';
import 'package:corrugation/home_page.dart';
import 'package:corrugation/record_store.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class FakeSocket extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final incoming = StreamController<dynamic>();

  @override
  Future<void> get ready => Future.value();
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  WebSocketSink get sink => _Sink();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sink implements WebSocketSink {
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A server whose records and answers tests can change.
class FakeServer {
  List<Map<String, Object?>> records = [
    {'ID': 1, 'Title': 'Garage', 'ReferenceNumber': 'CZM1'},
    {'ID': 2, 'ParentID': 1, 'Title': 'Tool box'},
    {'ID': 3, 'ParentID': 2, 'Title': 'Iron', 'Description': 'Red one'},
    {'ID': 4, 'Title': 'Kitchen'},
  ];
  int searchStatus = 200;
  bool indexer = true;
  List<int> hits = [3];
  Map<String, Object?> progress = {};
  int recordsStatus = 200;

  /// Whether it is new enough to preview labels.
  bool labelDrawings = true;
  final searches = <Map<String, String>>[];

  /// Requests that change something, as "METHOD path body".
  final writes = <String>[];

  /// Paths that fail, as "METHOD path".
  final failing = <String>{};
  int nextPhoto = 100;
  int nextRecord = 50;

  /// Holds up photos until completed.
  Completer<void>? stalled;
  Map<String, Object?> suggestion = {'status': 'pending'};

  /// By container; null if the server is too old to name them.
  Map<int, Map<String, Object?>>? names = {};
  Map<String, Object?> userConfig = {};
  Map<String, Object?> serverConfig = {
    'infinityTextModel': 'bge',
    'infinityTextQueryPrefix': 'query: ',
    'enabledBarcodeFormats': ['QR_CODE'],
    'ollamaNumCtx': 4096,
    'ollamaSuggestPrompt': 'Name it.',
    'ollamaContentsPrompt': 'Label it.',
    'logLevel': 'panic',
    'allowLocalUsernameLogin': false,
    'envInfinityTextModel': 'bge',
    'envOllamaNumCtx': 0,
  };

  /// Whether each is an admin.
  Map<String, bool> users = {'': false, 'me': true, 'a/b c': false};
  List<Map<String, Object?>> keys = [];
  bool admin = false;
  Map<String, List<Map<String, Object?>>> jobs = {
    'embeddings': [],
    'suggestions': [],
  };
  FakeSocket socket = FakeSocket();

  /// What it was reached as.
  final hosts = <String>{};
  String? saved = 'tok';

  Future<http.Response> answer(http.Request request) async {
    hosts.add(request.url.host);
    final query = request.url.queryParameters;
    http.Response json(Object? body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);
    final path = request.url.path;
    if (request.method != 'GET') {
      final upload = request.headers['content-type']?.startsWith('multipart');
      writes.add(
        '${request.method} $path ${upload ?? false ? '<photo>' : request.body}'
            .trim(),
      );
    }
    if (failing.contains('${request.method} $path')) {
      return json({'title': 'Broken'}, 500);
    }
    final id = int.tryParse(path.split('/').last);
    if (path.endsWith('/jobs') || path.contains('/jobs/')) {
      final kind = jobs[path.split('/')[2]]!;
      if (request.method == 'DELETE') {
        writes.last = '${request.method} $path ${request.url.query}'.trim();
        kind.removeWhere(
          (j) => id == null ? j['status'] == query['status'] : j['id'] == id,
        );
      }
      if (request.method != 'GET') return http.Response('', 204);
      final found = [
        for (final j in kind)
          if (query['status'] == null || j['status'] == query['status']) j,
      ];
      return json({
        'jobs': found.take(int.parse(query['limit']!)).toList(),
        'total': found.length,
      });
    }
    if (path.startsWith('/api/record/') && id != null) {
      if (request.method == 'GET') {
        return json(records.singleWhere((r) => r['ID'] == id));
      }
      return json(_change(request, id));
    }
    if (path.startsWith('/api/artifact/') && request.method == 'DELETE') {
      for (final r in records) {
        r['Artifacts'] = [
          for (final a in r['Artifacts'] as List? ?? [])
            if (a['ID'] != id) a,
        ];
      }
      return http.Response('', 204);
    }
    if (path.startsWith('/api/record/') && path.endsWith('/suggestion')) {
      final names = this.names;
      if (names == null) return http.Response('', 404);
      return json(names[int.parse(path.split('/')[3])] ?? {'status': 'none'});
    }
    if (path.endsWith('/suggestion')) return json(suggestion);
    if (path.endsWith('/similar')) {
      searches.add({'similar': path.split('/')[3]});
      return json(_hits, searchStatus);
    }
    if (path.startsWith('/api/backfill/') && request.method == 'POST') {
      return http.Response('', 204);
    }
    if (path.startsWith('/api/users/')) {
      users[request.url.pathSegments[2]] =
          (jsonDecode(request.body) as Map)['isAdmin'] as bool;
      return json({});
    }
    if (path.startsWith('/api/apikeys/')) {
      keys.removeWhere((k) => k['id'] == id);
      return http.Response('', 204);
    }
    switch (path) {
      case '/api/record':
        final added = {'ID': nextRecord++, ..._fields(request)};
        records.add(added);
        return json(added);
      case '/api/artifact':
        await stalled?.future;
        return json(nextPhoto++);
      case '/api/suggest':
        return json(suggestion);
      case '/api/search/image':
        return json(_hits, searchStatus);
      case '/api/records/nextref':
        return json(12);
      case '/api/records' when query.containsKey('search'):
        searches.add(query);
        if (!indexer && query.containsKey('searchTextEmbedded')) {
          return json({'title': 'Internal Server Error'}, 500);
        }
        return json(_hits, searchStatus);
      case '/api/records':
        return json(records, recordsStatus);
      case '/api/embeddings/search-progress':
        return json(progress);
      case '/api/labels/sheet':
        return json({
          'columns': 3,
          'rows': 10,
          'byColumn': true,
          'labelWidth': 189,
          'labelHeight': 72,
          'pageWidth': 612,
          'pageHeight': 792,
          'left': 14,
          'top': 36,
          'columnGap': 8.5,
          'rowGap': 0,
          'corner': 7.2,
        });
      case '/api/labels/drawing':
        if (!labelDrawings) return http.Response('{}', 404);
        final asked = jsonDecode(request.body) as Map<String, dynamic>;
        final sheets = ((asked['labels'] as List).length + 29) ~/ 30;
        return json({
          'drawing': {
            'codes': [
              {
                'x': 18, 'y': 40, 'w': 60, 'h': 60, //
                'columns': 3, 'rows': 3, 'bits': 'qoA=',
              },
            ],
            'texts': [
              {
                'text': 'A1', 'cx': 97, 'cy': 72, 'turn': 90, //
                'x': -32, 'y': 8, 'width': 64, 'size': 22, 'tall': 1.5,
              },
            ],
          },
          'sheet': min(
            sheets,
            int.parse(request.url.queryParameters['sheet']!),
          ),
          'sheets': sheets,
          'warnings': ['CZM1: may not scan'],
        });
      case '/api/labels':
        return json({
          'pdf': 'JVBERi0=',
          'sheets': 1,
          'warnings': ['CZM1: may not scan'],
        });
      case '/api/config/global':
        if (request.method == 'PUT') {
          serverConfig = jsonDecode(request.body) as Map<String, Object?>;
        }
        return json({r'$schema': 'x', ...serverConfig});
      case '/api/backfill/preview':
        return json({
          'records': 1,
          'artifacts': 2,
          'suggestions': 3,
          'legacyEmbeddings': 4,
        });
      case '/api/ollama/pull':
        return http.Response('', 202);
      case '/api/users':
        return json([
          for (final MapEntry(key: name, value: admin) in users.entries)
            {'id': 1, 'username': name, 'isAdmin': admin},
        ]);
      case '/api/apikeys':
        if (request.method == 'POST') {
          final key = {
            'id': 9,
            'hint': 'crg_abcdef',
            'createdAt': '2026-12-01T12:00:00Z',
            'lastUsedAt': null,
            ...jsonDecode(request.body) as Map<String, Object?>,
          };
          keys.add(key);
          return json({'key': key, 'token': 'crg_abcdefghij'}, 201);
        }
        return json(keys);
      case '/api/config/user':
        if (request.method == 'PUT') {
          userConfig = jsonDecode(request.body) as Map<String, Object?>;
        }
        return json({r'$schema': 'x', ...userConfig});
      case '/api/capabilities':
        return json({
          'barcodeFormats': [
            {'value': 'QR_CODE', 'label': 'QR Code'},
            {'value': 'EAN_13', 'label': 'EAN-13'},
          ],
        });
      case '/api/ollama/models':
        return json(['llava', 'moondream']);
      case '/api/embeddings/user':
        return http.Response('', 204);
      case '/api/me':
        return json({'username': 'me', 'isAdmin': admin});
      case '/api/auth/config':
        return json({'enabled': true});
    }
    return http.Response('', 404);
  }

  List<Object?> get _hits => [
    for (final r in records)
      if (hits.contains(r['ID'])) r,
  ];

  static Map<String, Object?> _fields(http.Request request) {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    return {
      ...body,
      if (body['Artifacts'] case final List<dynamic> ids)
        'Artifacts': [
          for (final id in ids) {'ID': id},
        ],
      if (body['ParentID'] == 0) 'ParentID': null,
    };
  }

  Object? _change(http.Request request, int id) {
    if (request.method == 'DELETE') {
      records.removeWhere((r) => r['ID'] == id);
      return null;
    }
    final i = records.indexWhere((r) => r['ID'] == id);
    return records[i] = {...records[i], ..._fields(request)};
  }
}

Future<({Session session, AppRouter router})> openHome(
  WidgetTester tester,
  FakeServer server, {
  Map<String, String> link = const {},
}) async {
  // What pulses while the AI works would never settle.
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  final session = Session(
    Uri.parse('https://box.example'),
    token: 'tok',
    saveToken: (t) async => server.saved = t,
    client: MockClient((r) => server.answer(r)),
  );
  await session.start();
  late final AppRouter router;
  router = AppRouter(
    pageBuilder: () => MaterialPage(
      child: HomePage(
        settings: Settings(server: session.server),
        onSettings: (_) async {},
        session: session,
        router: router,
        store: RecordStore(
          session.api,
          uploads: session.uploads,
          connect: (_) => server.socket,
        ),
      ),
    ),
  );
  if (link.isNotEmpty) router.replace(link);
  await tester.pumpWidget(
    MaterialApp.router(
      routerDelegate: router,
      backButtonDispatcher: RootBackButtonDispatcher(),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  return (session: session, router: router);
}
