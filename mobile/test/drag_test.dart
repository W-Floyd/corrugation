import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:corrugation/app_router.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/new_photo.dart';
import 'package:corrugation/record_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late AppRouter router;

  Future<void> open(
    WidgetTester tester, {
    Map<String, String> link = const {},
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    router = (await openHome(tester, server, link: link)).router;
  }

  setUp(() => server = FakeServer());

  Finder card(String name) => find.widgetWithText(RecordCard, name);

  Future<void> drag(
    WidgetTester tester,
    Finder from,
    Finder to, {
    PointerDeviceKind kind = PointerDeviceKind.mouse,
  }) async {
    final gesture = await tester.startGesture(
      tester.getCenter(from),
      kind: kind,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(10, 0));
    await gesture.moveTo(tester.getCenter(to));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('drags an item into another, and undoes it', (tester) async {
    await open(tester);
    await drag(tester, card('Kitchen'), card('Garage'));
    expect(find.text('Moved Kitchen to Garage'), findsOneWidget);
    expect(card('Kitchen'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(server.writes, [
      'PATCH /api/record/4 {"ParentID":1}',
      'PATCH /api/record/4 {"ParentID":0}',
    ]);
    await tester.pump(const Duration(seconds: 5));
  });

  // Where, what is dragged onto which name in the path, and where it goes.
  for (final (onto, want) in [
    ('World', ['PATCH /api/record/3 {"ParentID":0}']),
    ('Garage', ['PATCH /api/record/3 {"ParentID":1}']),
    // Where it is.
    ('Tool box', <String>[]),
  ]) {
    testWidgets('drags up to $onto', (tester) async {
      await open(tester, link: {'r': '2'});
      await drag(tester, card('Iron'), find.widgetWithText(TextButton, onto));
      expect(server.writes, want);
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('an unsteady click is still a click, and a finger scrolls', (
    tester,
  ) async {
    await open(tester);
    await drag(
      tester,
      card('Kitchen'),
      card('Garage'),
      kind: PointerDeviceKind.touch,
    );
    expect(server.writes, isEmpty);
    final gesture = await tester.startGesture(
      tester.getCenter(card('Garage')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(4, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(router.query, {'r': '1'});
  });

  testWidgets('scrolls when dragging to the edge', (tester) async {
    server.records = [
      for (var i = 1; i <= 60; i++) {'ID': i, 'Title': 'Item $i'},
    ];
    await open(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(card('Item 1')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(10, 0));
    await gesture.moveTo(const Offset(300, 790));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(card('Item 1'), findsNothing);
    await gesture.moveTo(const Offset(300, 450));
    await tester.pumpAndSettle();
    // The list can't be dropped on until it has stopped, and the mouse moves.
    await gesture.moveBy(const Offset(1, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(server.writes.single, startsWith('PATCH /api/record/1 {"ParentID"'));
    await tester.pump(const Duration(seconds: 5));
  });

  const inventory = [
    Record(id: 1),
    Record(id: 2, parentId: 1),
    Record(id: 3, parentId: 2),
    Record(id: 4),
  ];
  for (final (record, into, want) in [
    (1, 4, true),
    (3, 0, true),
    (3, 1, true),
    // Itself, what it holds at any depth, and where it is.
    (1, 1, false),
    (1, 2, false),
    (1, 3, false),
    (3, 2, false),
    (1, 0, false),
  ]) {
    test('$record ${want ? 'can' : 'can’t'} go into $into', () {
      expect(Inventory(inventory).canHold(into, inventory[record - 1]), want);
    });
  }

  for (final (name, type, want) in [
    ('a.JPG', null, true),
    ('a.heic', '', true),
    ('a', 'image/png', true),
    ('a.png', 'text/plain', false),
    ('a.svg', 'image/svg+xml', false),
    ('a.pdf', null, false),
    ('png', null, true),
    ('a', null, false),
  ]) {
    test('"$name" of type $type ${want ? 'is' : 'isn’t'} a photo', () {
      expect(isPhoto(name, type), want);
    });
  }

  group('photos', () {
    late Directory folder;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('drop');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/image_picker'),
            (_) async => null,
          );
    });
    tearDown(() => folder.deleteSync(recursive: true));

    Future<void> system(WidgetTester tester, String what, Object? details) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'desktop_drop',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(what, details),
          ),
          (_) {},
        );

    Future<void> hover(WidgetTester tester, Offset at) async {
      await system(tester, 'entered', [at.dx, at.dy]);
      await system(tester, 'updated', [at.dx, at.dy]);
      await tester.pump();
    }

    Future<void> drop(WidgetTester tester, List<String> names) async {
      final files = [
        for (final name in names)
          (File('${folder.path}/$name')..writeAsBytesSync(_png)).path,
      ];
      // Reading files needs real time.
      await tester.runAsync(() async {
        await system(tester, 'performOperation', files);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
    }

    testWidgets('land on an item', (tester) async {
      server.records.last['Artifacts'] = [
        {'ID': 7},
      ];
      await open(tester);
      await hover(tester, tester.getCenter(card('Kitchen')));
      expect(find.text('Add photos to Kitchen'), findsOneWidget);
      await drop(tester, ['a.png', 'notes.txt', 'b.jpg']);
      expect(server.writes, [
        'POST /api/artifact <photo>',
        'POST /api/artifact <photo>',
        'PATCH /api/record/4 {"Artifacts":[7,100,101]}',
      ]);
      expect(find.text('2 photos added to Kitchen'), findsOneWidget);
      expect(find.text('Add photos to Kitchen'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('land on the details', (tester) async {
      await open(tester, link: {'r': '1'});
      await hover(tester, const Offset(1100, 700));
      await drop(tester, ['a.png']);
      expect(server.writes.last, 'PATCH /api/record/1 {"Artifacts":[100]}');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('elsewhere start a new item, and add to its form', (
      tester,
    ) async {
      await open(tester, link: {'r': '1'});
      await hover(tester, const Offset(400, 700));
      expect(find.text('New item in Garage'), findsOneWidget);
      await drop(tester, ['a.png']);
      expect(find.text('In Garage'), findsOneWidget);
      expect(find.byTooltip('Remove photo'), findsOneWidget);
      await hover(tester, const Offset(400, 400));
      expect(find.text('Add photos'), findsOneWidget);
      await drop(tester, ['b.png']);
      // Only to the form, and not to the list under it.
      expect(find.byTooltip('Remove photo'), findsNWidgets(2));
      expect(server.writes, isEmpty);
    });

    testWidgets('are not taken by a covered page, nor anything else', (
      tester,
    ) async {
      await open(tester);
      await hover(tester, tester.getCenter(card('Kitchen')));
      await drop(tester, ['notes.txt']);
      expect(find.text('Only photos can be dropped here'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pumpAndSettle();
      await hover(tester, const Offset(400, 400));
      await drop(tester, ['a.png']);
      expect(server.writes, isEmpty);
      expect(find.text('Move Garage'), findsOneWidget);
    });
  });
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);
