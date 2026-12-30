import 'dart:convert';

import 'package:corrugation/finder_page.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/label_camera.dart';
import 'package:corrugation/label_pick.dart';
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
  Object? picked;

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
    LabelPick Function(Record)? pick,
    int? here,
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
    opened = picked = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final record = store.inventory![target]!;
              final got = await Navigator.push<Object>(
                context,
                MaterialPageRoute(
                  builder: (_) => FinderPage(
                    settings: Settings(server: session.server),
                    store: store,
                    target: pick == null ? record : null,
                    pick: pick?.call(record),
                    here: store.inventory![here ?? 0],
                  ),
                ),
              );
              pick == null ? opened = got as Query? : picked = got;
            },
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

  /// The channel of the camera that shows.
  String? camera;

  /// Pretends there is a camera, and returns what it is told as "method arguments".
  List<String> fakeCamera(WidgetTester tester) {
    camera = null;
    final told = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method != 'create') return null;
      // Ids count up from test to test.
      final id = (call.arguments as Map)['id'];
      camera = 'corrugation/label_camera/$id';
      messenger.setMockMethodCallHandler(
        MethodChannel('corrugation/label_camera/$id'),
        (call) async {
          told.add('${call.method} ${call.arguments}');
          return switch (call.method) {
            'snap' => _pixel,
            'snapAll' => [_pixel, _pixel],
            _ => null,
          };
        },
      );
      return 0;
    });
    return told;
  }

  testWidgets('focuses where tapped, but not through its own controls', (
    tester,
  ) async {
    final told = fakeCamera(tester);
    await start(tester, 3, camera: true);
    await tester.tapAt(const Offset(200, 450));
    await tester.pump();
    expect(told, ['focus [0.25, 0.75]']);
    await tester.tap(find.widgetWithText(ListTile, 'Iron'));
    await tester.pump(const Duration(seconds: 2));
    expect(told, hasLength(1));
  });

  /// Shows the camera a label at 400, 300 of its 800 x 600 view.
  Future<void> showLabel(WidgetTester tester, String url) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      camera!,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('frame', {
          'width': 800.0,
          'height': 600.0,
          'codes': [
            {
              'text': url,
              'corners': [
                380.0,
                280.0,
                420.0,
                280.0,
                420.0,
                320.0,
                380.0,
                320.0,
              ],
            },
          ],
        }),
      ),
      (_) {},
    );
    await tester.pump();
  }

  // For the tool box, which is in the garage and holds the iron.
  for (final (pick, title, label, want, says) in [
    (LabelPick.home, 'Move Tool box', '?r=4', 4, null),
    (
      LabelPick.home,
      'Move Tool box',
      '?l=CZM1',
      null,
      'Tool box is in Garage already',
    ),
    (LabelPick.home, 'Move Tool box', '?r=2', null, 'That is Tool box itself'),
    (LabelPick.home, 'Move Tool box', '?r=3', null, 'Iron is inside Tool box'),
    (LabelPick.home, 'Move Tool box', '?r=99', null, 'No item has this label'),
    (LabelPick.number, 'Number Tool box', '?l=%20CzM18', 'CzM18', null),
    (
      LabelPick.number,
      'Number Tool box',
      '?l=czm1',
      null,
      'czm1 is the label of Garage already',
    ),
    (
      LabelPick.number,
      'Number Tool box',
      '?r=2',
      null,
      'This label has no reference number',
    ),
    // Tool box is in Garage, and holds Iron.
    (LabelPick.bring, 'Move to Tool box', '?r=4', 4, null),
    (
      LabelPick.bring,
      'Move to Tool box',
      '?l=CZM1',
      null,
      'Tool box is inside Garage',
    ),
    (
      LabelPick.bring,
      'Move to Tool box',
      '?r=3',
      null,
      'Iron is in Tool box already',
    ),
    (
      LabelPick.bring,
      'Move to Tool box',
      '?r=2',
      null,
      'That is Tool box itself',
    ),
    (
      (Record _) => LabelPick.number(null),
      'Number the new item',
      '?l=CZM18',
      'CZM18',
      null,
    ),
  ]) {
    testWidgets('$title: $label by camera gives $want', (tester) async {
      final told = fakeCamera(tester);
      await start(tester, 2, camera: true, pick: pick);
      expect(find.text(title), findsOneWidget);
      await showLabel(tester, 'https://box.example/$label');
      // Seeing it isn't picking it.
      await tester.pump(const Duration(milliseconds: 300));
      expect(picked, isNull);
      expect(find.text(title), findsOneWidget);
      await tester.longPressAt(const Offset(200, 450));
      await tester.pump();
      expect(told.where((t) => t.startsWith('snap')), isEmpty);
      await showLabel(tester, 'https://box.example/$label');
      await tap(tester, find.byType(LabelCamera));
      expect(picked, want);
      expect(find.text(title), want == null ? findsOneWidget : findsNothing);
      if (says != null) expect(find.text(says), findsOneWidget);
    });
  }

  testWidgets('an item keeps the label it has', (tester) async {
    fakeCamera(tester);
    await start(tester, 1, camera: true, pick: LabelPick.number);
    await showLabel(tester, 'https://box.example/?l=CZM1');
    await tap(tester, find.byType(LabelCamera));
    expect(picked, 'CZM1');
  });

  // The view is 800 x 600, so what is snapped is 270 square.
  for (final (where, at, want) in [
    ('in the middle', const Offset(400, 300), [265, 165, 270, 270]),
    ('at the edge', const Offset(799, 300), [530, 165, 270, 270]),
  ]) {
    testWidgets('holding $where searches for what is there', (tester) async {
      final told = fakeCamera(tester);
      await start(tester, 4, camera: true);
      await tester.longPressAt(at);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final [left, top, width, height] = [
        for (final n in told.single.substring(6).split(', '))
          double.parse(n.replaceAll(']', '')),
      ];
      expect(
        [
          left * 800,
          top * 600,
          width * 800,
          height * 600,
        ].map((n) => n.round()),
        want,
      );
      expect(server.writes, ['POST /api/search/image <photo>']);
      expect(find.text('Garage › Tool box'), findsOneWidget);
      await tap(tester, find.widgetWithText(ListTile, 'Iron'));
      await tester.pumpAndSettle();
      expect(opened, {'r': '2', 'i': '3'});
    });
  }

  testWidgets('a button searches for all the camera sees', (tester) async {
    final told = fakeCamera(tester);
    await start(tester, 4, camera: true);
    await tap(tester, find.byTooltip('Search by what the camera sees'));
    expect(told, ['snapAll null']);
    expect(server.writes, List.filled(2, 'POST /api/search/image <photo>'));
    await tester.pump();
    // Once, though both squares found it.
    expect(find.widgetWithText(ListTile, 'Iron'), findsOneWidget);
  });

  Object? home(int id) =>
      server.records.singleWhere((r) => r['ID'] == id)['ParentID'];

  testWidgets('moves what looks like it to where it was opened from', (
    tester,
  ) async {
    fakeCamera(tester);
    server.hits = [1, 3];
    await start(tester, 4, camera: true, here: 4);
    await tap(tester, find.byTooltip('Search by what the camera sees'));
    await tester.pump();
    expect(find.textContaining('moves it to Kitchen'), findsOneWidget);
    final row = find.widgetWithText(ListTile, 'Iron');
    Finder inRow(Finder what) => find.descendant(of: row, matching: what);
    final move = inRow(find.byTooltip('Move to Kitchen'));

    server.failing.add('PATCH /api/record/3');
    await tap(tester, move);
    expect(inRow(find.text('Couldn’t move it: Broken')), findsOneWidget);
    server.failing.clear();
    await tap(tester, move);
    expect(home(3), 4);
    expect(inRow(find.text('Kitchen')), findsOneWidget);
    // The rest are still there to move, and this to take back.
    expect(find.byTooltip('Move to Kitchen'), findsOneWidget);
    await tap(tester, inRow(find.text('Undo')));
    expect(home(3), 2);
    expect(inRow(find.text('Garage › Tool box')), findsOneWidget);
    expect(opened, isNull);
  });

  testWidgets('moves what is searched for, but not what can’t be', (
    tester,
  ) async {
    // Tool box, which is in Garage.
    await start(tester, 3, here: 2);
    // Iron is there already.
    expect(find.byTooltip('Move to Tool box'), findsNothing);
    await tap(tester, find.byTooltip('Clear'));
    await tester.enterText(find.byType(EditableText), 'e');
    await tester.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(ListTile, 'Garage'), findsOneWidget);
    expect(find.byTooltip('Move to Tool box'), findsOneWidget);
    await tap(tester, find.widgetWithText(ListTile, 'Kitchen'));
    await tap(tester, find.byTooltip('Move to Tool box'));
    expect(home(4), 2);
    expect(find.text('Undo'), findsOneWidget);
  });

  testWidgets('offers no moving from the top level', (tester) async {
    await start(tester, 3);
    expect(find.byIcon(Icons.move_to_inbox), findsNothing);
  });

  testWidgets('says when a search by holding fails', (tester) async {
    fakeCamera(tester);
    server.searchStatus = 500;
    await start(tester, 4, camera: true);
    await tester.longPressAt(const Offset(400, 300));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Search failed: '), findsOneWidget);
  });
}

/// A PNG.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);
