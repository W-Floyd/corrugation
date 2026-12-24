import 'package:corrugation/finder_page.dart';
import 'package:corrugation/place.dart';
import 'package:corrugation/record_store.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  Query? opened;

  // The camera view repaints for as long as it shows, so never settles.
  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> start(
    WidgetTester tester,
    int target, {
    bool camera = false,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      (_) async => {1: camera ? 1 : 0},
    );
    final session = Session(
      Uri.parse('https://box.example'),
      token: 'tok',
      saveToken: (_) async {},
      client: MockClient(
        (r) async => r.url.path == '/api/artifact/7'
            ? http.Response('photo', 200)
            : await server.answer(r),
      ),
    );
    final store = RecordStore(session.api, connect: (_) => server.socket);
    addTearDown(store.dispose);
    store.start();
    await store.reload();
    opened = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => opened = await Navigator.push<Query>(
              context,
              MaterialPageRoute(
                builder: (_) => FinderPage(
                  settings: Settings(server: session.server),
                  store: store,
                  target: store.inventory![target],
                ),
              ),
            ),
            child: const Text('Start'),
          ),
        ),
      ),
    );
    await tap(tester, find.text('Start'));
  }

  setUp(() => server = FakeServer());

  testWidgets('starts on an item, opens it, and can look for another', (
    tester,
  ) async {
    await start(tester, 3);
    expect(find.textContaining('In Garage › Tool box'), findsOneWidget);
    expect(find.widgetWithText(SearchBar, 'Iron'), findsOneWidget);

    await tap(tester, find.byTooltip('Clear'));
    expect(find.text('Open'), findsNothing);
    await tester.enterText(find.byType(EditableText), 'iron');
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, find.widgetWithText(ListTile, 'Iron'));
    await tap(tester, find.text('Open'));
    await tester.pumpAndSettle();
    expect(opened, {'r': '2', 'i': '3'});
  });

  const photo = [
    {'ID': 7},
  ];
  for (final (what, item, box, want) in [
    ('nothing', {}, {}, 'It has no label or photo to find it by'),
    (
      'a photo',
      {'Artifacts': photo},
      {},
      'Not spotted yet – pan slowly, or move closer',
    ),
    (
      'blank reference numbers',
      {'Artifacts': photo, 'ReferenceNumber': ''},
      {'ReferenceNumber': ' '},
      'Not spotted yet – pan slowly, or move closer',
    ),
    (
      'its own label',
      {'ReferenceNumber': 'CZM5'},
      {},
      'Not in view – look for label CZM5',
    ),
    (
      'a labelled container',
      {},
      {'ReferenceNumber': 'CZM4'},
      'Not in view – look for label CZM4',
    ),
    (
      'everything',
      {'Artifacts': photo, 'ReferenceNumber': 'CZM5'},
      {'ReferenceNumber': 'CZM4'},
      'Not in view – look for label CZM5 or CZM4, or the item',
    ),
  ]) {
    testWidgets('says how to find an item with $what', (tester) async {
      server.records = [
        {'ID': 4, 'Title': 'Christmas', ...box},
        {'ID': 5, 'ParentID': 4, 'Title': 'Bell', ...item},
      ];
      await start(tester, 5);
      expect(find.textContaining('Can’t compare'), findsNothing);
      expect(find.text('In Christmas\n$want'), findsOneWidget);
    });
  }

  testWidgets('doesn’t suggest looking for a photo it can’t get', (
    tester,
  ) async {
    server.records = [
      {
        'ID': 5,
        'Title': 'Bell',
        'Artifacts': [
          {'ID': 8},
        ],
      },
    ];
    await start(tester, 5);
    expect(
      find.textContaining('It has no label to look for\nCan’t compare'),
      findsOneWidget,
    );
  });

  testWidgets('names the nearest labelled container', (tester) async {
    await start(tester, 3);
    expect(
      find.text('In Garage › Tool box\nNot in view – look for label CZM1'),
      findsOneWidget,
    );
  });

  testWidgets('goes by the AI\'s name for want of another', (tester) async {
    server.records = [
      {'ID': 5, 'Artifacts': photo},
    ];
    await start(tester, 5);
    expect(find.widgetWithText(SearchBar, '#5'), findsOneWidget);
    server
      ..suggestion = {'status': 'ready', 'name': 'Bell'}
      ..socket.incoming.add('suggestion_progress:3:artifact:7');
    await tester.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(SearchBar, 'Bell'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Bell'), findsOneWidget);
    expect(find.text('#5'), findsNothing);
  });

  testWidgets('focuses where tapped, but not through its own controls', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final focused = <Object?>[];
    messenger
      ..setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async => call.method == 'create' ? 0 : null,
      )
      ..setMockMethodCallHandler(
        const MethodChannel('corrugation/label_camera/0'),
        (call) async {
          if (call.method == 'focus') focused.add(call.arguments);
          return null;
        },
      );
    await start(tester, 3, camera: true);
    await tester.tapAt(const Offset(200, 450));
    await tester.pump();
    expect(focused, [
      [0.25, 0.75],
    ]);
    await tester.tap(find.widgetWithText(ListTile, 'Iron'));
    await tester.pump(const Duration(seconds: 2));
    expect(focused, hasLength(1));
  });
}
