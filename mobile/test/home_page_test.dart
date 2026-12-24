import 'dart:async';
import 'dart:convert';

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

class _Socket extends StreamChannelMixin<dynamic> implements WebSocketChannel {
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

/// A server whose records and search answers tests can change.
class _Server {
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
  final searches = <Map<String, String>>[];
  final socket = _Socket();
  String? saved = 'tok';

  Future<http.Response> answer(http.Request request) async {
    final query = request.url.queryParameters;
    http.Response json(Object? body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);
    switch (request.url.path) {
      case '/api/records' when query.containsKey('search'):
        searches.add(query);
        if (!indexer && query.containsKey('searchTextEmbedded')) {
          return json({'title': 'Internal Server Error'}, 500);
        }
        return json([
          for (final r in records)
            if (hits.contains(r['ID'])) r,
        ], searchStatus);
      case '/api/records':
        return json(records, recordsStatus);
      case '/api/embeddings/search-progress':
        return json(progress);
      case '/api/me':
        return json({'username': 'me'});
      case '/api/auth/config':
        return json({'enabled': true});
    }
    return http.Response('', 404);
  }
}

void main() {
  late _Server server;
  late AppRouter router;
  late Session session;

  Future<void> open(
    WidgetTester tester, {
    Map<String, String> link = const {},
  }) async {
    server = _Server();
    session = Session(
      Uri.parse('https://box.example'),
      token: 'tok',
      saveToken: (t) async => server.saved = t,
      client: MockClient((r) => server.answer(r)),
    );
    await session.start();
    router = AppRouter(
      pageBuilder: () => MaterialPage(
        child: HomePage(
          settings: Settings(server: session.server),
          onSettings: (_) async {},
          session: session,
          router: router,
          store: RecordStore(session.api, connect: (_) => server.socket),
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
  }

  Future<bool> back(WidgetTester tester) async {
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    return handled;
  }

  testWidgets('goes into a container and back out', (tester) async {
    await open(tester);
    expect(find.text('Garage'), findsOneWidget);
    expect(find.text('Kitchen'), findsOneWidget);
    expect(find.text('Tool box'), findsNothing);

    await tester.tap(find.text('Garage'));
    await tester.pumpAndSettle();
    expect(find.text('Tool box'), findsOneWidget);
    expect(find.text('Kitchen'), findsNothing);
    expect(router.query, {'r': '1'});

    expect(await back(tester), isTrue);
    expect(find.text('Kitchen'), findsOneWidget);
    expect(await back(tester), isFalse);
  });

  testWidgets('an empty record opens its details, then its place', (
    tester,
  ) async {
    await open(tester, link: {'r': '2'});
    await tester.tap(find.text('Iron'));
    await tester.pumpAndSettle();
    expect(find.text('In Garage › Tool box'), findsOneWidget);
    await tester.tap(find.text('Show in place'));
    await tester.pumpAndSettle();
    expect(router.query, {'r': '2', 'i': '3'});
  });

  testWidgets('Back from a link into the middle reaches the top level', (
    tester,
  ) async {
    await open(tester, link: {'l': 'czm1'});
    expect(find.text('Tool box'), findsOneWidget);
    expect(await back(tester), isTrue);
    expect(find.text('Kitchen'), findsOneWidget);
  });

  testWidgets('says when a link leads nowhere', (tester) async {
    await open(tester, link: {'l': 'CZM9'});
    expect(find.text('There is no record CZM9'), findsOneWidget);
    expect(find.text('Kitchen'), findsOneWidget);
  });

  testWidgets('searches where it is, and Back returns there', (tester) async {
    await open(tester, link: {'r': '1'});
    await tester.enterText(find.byType(TextField), 'iro');
    await tester.enterText(find.byType(TextField), 'iron');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(server.searches, hasLength(1));
    expect(server.searches.single, containsPair('id', '1'));
    expect(server.searches.single, containsPair('search', 'iron'));
    expect(find.text('Garage › Tool box'), findsOneWidget);
    expect(router.query, {'r': '1', 'q': 'iron'});

    await tester.tap(find.text('Everywhere'));
    await tester.pumpAndSettle();
    expect(server.searches.last, containsPair('global', 'true'));

    await tester.tap(find.text('Iron'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show in place'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'iron'), findsNothing);

    await back(tester);
    expect(find.widgetWithText(TextField, 'iron'), findsOneWidget);
    expect(find.text('Garage › Tool box'), findsOneWidget);

    FocusManager.instance.primaryFocus?.unfocus();
    await back(tester);
    expect(find.widgetWithText(TextField, 'iron'), findsNothing);
    expect(find.text('Tool box'), findsOneWidget);
  });

  const filters = <(String, List<String>, List<String>)>[
    ('filter:missing-image', ['Garage', 'Iron'], ['Kitchen']),
    ('filter:only-image', ['Kitchen'], ['Garage', 'Iron']),
  ];
  for (final (query, shown, hidden) in filters) {
    testWidgets(query, (tester) async {
      await open(tester);
      server.records.last['Artifacts'] = [
        {'ID': 9},
      ];
      server.socket.incoming.add('update');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      for (final name in shown) {
        expect(find.text(name), findsWidgets);
      }
      for (final name in hidden) {
        expect(find.text(name), findsNothing);
      }
      expect(server.searches, isEmpty);
    });
  }

  testWidgets('a partial search repeats once indexing is done', (tester) async {
    await open(tester);
    server
      ..searchStatus = 207
      ..hits = []
      ..progress = {
        'record': {
          'complete': [1],
          'pending': [3],
        },
      };
    await tester.enterText(find.byType(TextField), 'iron');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.textContaining('(1 of 2)'), findsOneWidget);

    server
      ..searchStatus = 200
      ..hits = [3]
      ..progress = {
        'record': {
          'complete': [1, 3],
          'pending': <int>[],
        },
      };
    server.socket.incoming.add('embedding_progress:7:record:3');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Iron'), findsOneWidget);
    expect(find.textContaining('Still indexing'), findsNothing);
    expect(server.searches, hasLength(2));
  });

  testWidgets('falls back to text when the indexer is down', (tester) async {
    await open(tester);
    server.indexer = false;
    await tester.enterText(find.byType(TextField), 'iron');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Iron'), findsOneWidget);
    expect(find.textContaining('only text matches'), findsOneWidget);
    expect(server.searches.last.keys, {
      'search',
      'global',
      'searchTextSubstring',
    });
  });

  testWidgets('shows changes made elsewhere', (tester) async {
    await open(tester);
    server.records.add({'ID': 5, 'Title': 'Attic'});
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Attic'), findsOneWidget);
  });

  testWidgets('keeps the records when the server goes away', (tester) async {
    await open(tester);
    server.recordsStatus = 502;
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Garage'), findsOneWidget);
    expect(find.textContaining('Can’t reach the server'), findsOneWidget);
  });

  testWidgets('a rejected token is forgotten', (tester) async {
    await open(tester);
    server.recordsStatus = 401;
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(session.state, SessionState.signedOut);
    expect(session.token, isNull);
    expect(server.saved, isNull);
  });

  testWidgets('scrolls to the item a link picks out', (tester) async {
    await open(tester);
    server.records = [
      for (var i = 1; i <= 60; i++) {'ID': i, 'Title': 'Item $i'},
    ];
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Item 50'), findsNothing);
    router.open({'i': '50'});
    await tester.pumpAndSettle();
    expect(find.text('Item 50').hitTestable(), findsOneWidget);
  });

  for (final width in [320.0, 1200.0]) {
    testWidgets('fits $width wide with large text', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await open(tester);
      server.records.add({
        'ID': 6,
        'Title': 'A very long name that has to wrap onto a second line',
        'ReferenceNumber': 'CYM15',
        'Quantity': 3,
        'Description': 'And a description that is long as well',
      });
      server.socket.incoming.add('update');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
