import 'dart:convert';

import 'package:corrugation/capture_page.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/record_store.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/settings.dart';
import 'package:corrugation/uploads.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'fake_server.dart';

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  late FakeServer server;
  late RecordStore store;
  late List<Upload> items;
  String? camera;
  Object? params;

  /// What taking a photo fails with.
  String? broken;
  late bool closed;
  Object? result;

  Future<void> tell(WidgetTester tester, String method, Object? what) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      camera!,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, what)),
      (_) {},
    );
    await tester.pump();
  }

  /// Shows labels with these links, from the middle outwards.
  Future<void> show(WidgetTester tester, List<String> links) =>
      tell(tester, 'frame', {
        'width': 300.0,
        'height': 400.0,
        'codes': [
          for (final (i, link) in links.indexed)
            {
              'text': link.startsWith('?') ? 'https://box.example/$link' : link,
              'corners': [
                for (final (x, y) in [(0, 0), (9, 0), (9, 9), (0, 9)]) ...[
                  150.0 + 40 * i + x,
                  200.0 + y,
                ],
              ],
            },
        ].reversed.toList(),
      });

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> start(WidgetTester tester) async {
    broken = null;
    closed = false;
    result = null;
    items = [];
    server = FakeServer();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'resize') {
        final asked = call.arguments as Map;
        return {'width': asked['width'], 'height': asked['height']};
      }
      if (call.method != 'create') return null;
      final created = call.arguments as Map;
      params = const StandardMessageCodec().decodeMessage(
        ByteData.sublistView(created['params'] as Uint8List),
      );
      camera = 'corrugation/label_camera/${created['id']}';
      messenger.setMockMethodCallHandler(MethodChannel(camera!), (call) async {
        if (call.method != 'take') return null;
        if (broken case final why?) {
          throw PlatformException(code: 'take', message: why);
        }
        return _pixel;
      });
      return 0;
    });
    final session = Session(
      Uri.parse('https://box.example'),
      token: 'tok',
      saveToken: (_) async {},
      client: MockClient(server.answer),
    );
    store = RecordStore(session.api, connect: (_) => server.socket);
    addTearDown(store.dispose);
    store.start();
    await store.reload();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => CapturePage(
                    settings: Settings(server: session.server),
                    store: store,
                    parent: 1,
                    place: 'Garage',
                    onItem: items.add,
                  ),
                ),
              );
              closed = true;
            },
            child: const Text('Start'),
          ),
        ),
      ),
    );
    await tap(tester, 'Start');
  }

  /// Number, container and photo count of each record made.
  List<Object?> made() => [
    for (final r in server.records.skip(4))
      [r['ReferenceNumber'], r['ParentID'], (r['Artifacts'] as List).length],
  ];

  testWidgets('takes several items, one with two photos and a label', (
    tester,
  ) async {
    await start(tester);
    expect(params, {'photos': true});
    expect(find.text('Next item'), findsNothing);

    await tap(tester, 'Take photo');
    expect(find.text('1 photo'), findsOneWidget);
    await show(tester, ['?l=CZM18']);
    await tap(tester, 'Use CZM18');
    // Its own label is no news.
    await show(tester, ['?l=CZM18']);
    expect(find.textContaining('Use'), findsNothing);
    await tap(tester, 'Same item');
    expect(find.text('CZM18 · 2 photos'), findsOneWidget);
    expect(server.writes, isEmpty);

    await tap(tester, 'Next item');
    expect(find.text('1 photo'), findsOneWidget);
    expect(made(), [
      ['CZM18', 1, 2],
    ]);

    await tap(tester, 'Done');
    await tester.pumpAndSettle();
    expect((closed, result), (true, null));
    expect(made(), [
      ['CZM18', 1, 2],
      [null, 1, 1],
    ]);
    expect(items, hasLength(2));
    expect(store.uploads.isEmpty, isTrue);
  });

  for (final (what, links, want) in [
    ('a free one', ['?l=New1'], 'Use New1'),
    ('one already used', ['?l=czm1'], 'czm1 is the label of Garage already'),
    ('one without a number', ['?r=77'], 'This label has no reference number'),
    ('the middle one', ['?l=A1', '?l=A2'], 'Use A1'),
    ('one that can be used', ['?l=CZM1', '?l=A2'], 'Use A2'),
    (
      'one of an item on its way',
      ['?l=x9'],
      'x9 is on another new item already',
    ),
    ('none of another site', ['http://evil.example/?l=A1'], null),
  ]) {
    testWidgets('offers $what', (tester) async {
      await start(tester);
      final other = store.uploads.add(
        const RecordFields(ref: 'X9'),
        const [],
        held: true,
      );
      await show(tester, links);
      expect(find.byType(Chip), findsNothing);
      await tap(tester, 'Take photo');
      await show(tester, links);
      if (want == null) {
        expect(find.textContaining('Use'), findsNothing);
      } else {
        expect(find.text(want), findsOneWidget);
        // Gone once out of sight.
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(want), findsNothing);
      }
      store.uploads.discard(other);
    });
  }

  testWidgets('a bad photo can be taken back', (tester) async {
    await start(tester);
    await tap(tester, 'Take photo');
    await tap(tester, 'Same item');
    await tester.tap(find.byTooltip('Remove the last photo'));
    await tester.pump();
    expect(find.text('1 photo'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove the last photo'));
    await tester.pump();
    expect(find.text('Photograph the first item'), findsOneWidget);
    await tap(tester, 'Done');
    expect(made(), isEmpty);
    expect(items, isEmpty);
  });

  testWidgets('a photo that fails changes nothing', (tester) async {
    await start(tester);
    await tap(tester, 'Take photo');
    broken = 'Too dark';
    await tap(tester, 'Next item');
    expect(find.text('Couldn’t take a photo: Too dark'), findsOneWidget);
    expect(find.text('1 photo'), findsOneWidget);
    expect(made(), isEmpty);
  });

  testWidgets('without a camera, offers the system’s', (tester) async {
    await start(tester);
    await tell(tester, 'error', 'In use');
    expect(find.text('In use'), findsOneWidget);
    await tap(tester, 'Use the camera app');
    await tester.pumpAndSettle();
    expect(result, true);
  });

  testWidgets('sends what it had if taken down', (tester) async {
    await start(tester);
    await tap(tester, 'Take photo');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(made(), [
      [null, 1, 1],
    ]);
  });

  for (final size in const [Size(320, 560), Size(412, 915), Size(915, 412)]) {
    testWidgets('fits $size with large text', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await start(tester);
      await tap(tester, 'Take photo');
      await show(tester, ['?l=CZM18']);
      expect(find.text('Next item').hitTestable(), findsOneWidget);
      expect(find.text('Use CZM18').hitTestable(), findsOneWidget);
    });
  }
}
