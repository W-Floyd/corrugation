import 'dart:async';
import 'dart:convert';

import 'package:corrugation/app_router.dart';
import 'package:corrugation/edit_page.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/move_page.dart';
import 'package:corrugation/recents.dart';
import 'package:corrugation/record_card.dart';
import 'package:corrugation/record_store.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/upload_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import 'fake_server.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _Picker extends ImagePickerPlatform {
  List<XFile> lost = [];
  final sources = <ImageSource>[];

  XFile get photo => XFile.fromData(_png, name: 'a.png', mimeType: 'image/png');

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    sources.add(source);
    return photo;
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [photo];

  @override
  Future<LostDataResponse> getLostData() async =>
      LostDataResponse(files: lost, type: RetrieveType.image);
}

void main() {
  late FakeServer server;
  late AppRouter router;
  late _Picker picker;

  Future<void> open(
    WidgetTester tester, {
    Map<String, String> link = const {},
    void Function()? before,
  }) async {
    ImagePickerPlatform.instance = picker = _Picker();
    server = FakeServer();
    recentHomes.clear();
    recentPlaces.clear();
    before?.call();
    router = (await openHome(tester, server, link: link)).router;
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    // File reads and image decoding need real time.
    await tester.runAsync(() async {
      await tester.tap(what);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> details(WidgetTester tester, String name) async {
    // Before its details, where those are beside the list.
    await tester.longPress(find.text(name).first);
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  Map<String, Object?> body(String write) =>
      jsonDecode(write.split(' ').skip(2).join(' ')) as Map<String, Object?>;

  testWidgets('adds an item with a photo, then picks it out', (tester) async {
    await open(tester, link: {'r': '1'});
    await tap(tester, find.byTooltip('New item'));
    expect(find.text('In Garage'), findsOneWidget);
    await tester.enterText(field('Name'), 'Drill');
    await tap(tester, find.text('Use 12'));
    await tap(tester, find.text('Choose photos'));
    await tap(tester, find.text('Save'));
    expect(server.writes.first, 'POST /api/artifact <photo>');
    expect(body(server.writes.last), {
      'Title': 'Drill',
      'ReferenceNumber': '12',
      'Description': null,
      'Quantity': null,
      'ParentID': 1,
      'ExcludeFromSuggestionSearch': false,
      'Artifacts': [100],
    });
    expect(server.writes, hasLength(2));
    expect(router.query, {'r': '1', 'i': '50'});
    expect(find.text('Drill'), findsOneWidget);
  });

  testWidgets('edits, keeping what changed elsewhere meanwhile', (
    tester,
  ) async {
    await open(tester, link: {'r': '2'});
    await details(tester, 'Iron');
    await tap(tester, find.text('Edit'));
    await tester.enterText(field('Name'), 'Flat iron');
    server.records[2]['Quantity'] = 4;
    server.records[2]['ParentID'] = 1;
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(server.writes, hasLength(1));
    expect(server.writes.single, startsWith('PUT /api/record/3 '));
    expect(body(server.writes.single), {
      'Title': 'Flat iron',
      'ReferenceNumber': null,
      'Description': 'Red one',
      'Quantity': 4,
      'ParentID': 1,
      'ExcludeFromSuggestionSearch': false,
    });
  });

  testWidgets('swaps photos, deleting last', (tester) async {
    await open(
      tester,
      before: () => server.records.last['Artifacts'] = [
        {'ID': 7},
        {'ID': 8},
      ],
    );
    await details(tester, 'Kitchen');
    await tap(tester, find.text('Edit'));
    await tap(tester, find.byTooltip('Remove photo').first);
    await tap(tester, find.text('Take photo'));
    await tap(tester, find.text('Save'));
    expect(server.writes, [
      'POST /api/artifact <photo>',
      'PATCH /api/record/4 {"Artifacts":[8,100]}',
      'DELETE /api/artifact/7',
    ]);
  });

  testWidgets('a new item that fails can be put right, uploading only once', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.byTooltip('New item'));
    await tester.enterText(field('Name'), 'Drill');
    await tap(tester, find.text('Choose photos'));
    server.failing.add('POST /api/record');
    await tap(tester, find.text('Save'));
    expect(find.text('Couldn’t add Drill: Broken'), findsOneWidget);
    await tap(tester, find.text('Couldn’t upload'));
    await tap(tester, find.text('Edit'));
    expect(find.byTooltip('Remove photo'), findsOneWidget);
    await tester.enterText(field('Drill'), 'Hammer');
    server.failing.clear();
    await tap(tester, find.text('Save'));
    expect(server.writes.where((w) => w.endsWith('<photo>')), hasLength(1));
    expect(body(server.writes.last), containsPair('Title', 'Hammer'));
    expect(find.text('Hammer'), findsOneWidget);
    expect(find.text('Drill'), findsNothing);
    expect(find.byType(UploadCard), findsNothing);
  });

  testWidgets('a failed item is discarded only when sure', (tester) async {
    await open(tester);
    server.failing.add('POST /api/artifact');
    await tap(tester, find.byTooltip('New item from a photo'));
    for (final (answer, left) in [
      ('Cancel', findsOneWidget),
      ('Discard', findsNothing),
    ]) {
      await tap(tester, find.text('More'));
      await tap(tester, find.text('Discard'));
      await tap(tester, find.text(answer).last);
      expect(find.byType(UploadCard), left);
    }
    expect(server.records, hasLength(4));
  });

  testWidgets('more can be added while an item uploads', (tester) async {
    await open(tester, link: {'r': '1'});
    final stalled = server.stalled = Completer();
    await tap(tester, find.byTooltip('New item from a photo'));
    expect(find.text('Uploading…'), findsOneWidget);
    await tap(tester, find.byType(UploadCard));
    await tap(tester, find.byTooltip('New item'));
    await tester.enterText(field('Name'), 'Drill');
    await tap(tester, find.text('Use 12'));
    await tap(tester, find.text('Save'));
    expect(find.byType(UploadCard), findsNWidgets(2));
    expect(find.text('Drill'), findsOneWidget);

    // The server doesn’t know that one is taken yet.
    await tap(tester, find.byTooltip('New item'));
    expect(find.text('Use 13'), findsOneWidget);
    await tester.enterText(field('Reference number'), '12');
    await tester.pump();
    expect(find.text('Already in use'), findsOneWidget);
    await tester.enterText(field('Reference number'), '');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(server.records, hasLength(4));
    stalled.complete();
    // One round trip after another.
    for (var i = 0; i < 5; i++) {
      await settle(tester);
    }
    expect(find.byType(UploadCard), findsNothing);
    expect(server.records.skip(4).map((r) => [r['Title'], r['Artifacts']]), [
      [
        null,
        [
          {'ID': 100},
          {'ID': 101},
        ],
      ],
      ['Drill', null],
    ]);
    expect(picker.sources, [ImageSource.camera, ImageSource.camera]);
  });

  testWidgets('an upload that fails fits a narrow screen with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await open(tester);
    server.failing.add('POST /api/artifact');
    await tap(tester, find.byTooltip('New item from a photo'));
    expect(find.text('Couldn’t upload'), findsOneWidget);
    await tap(tester, find.text('More'));
    expect(find.text('Discard'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says that something uploads elsewhere', (tester) async {
    await open(tester, link: {'r': '1'});
    final stalled = server.stalled = Completer();
    await tap(tester, find.byTooltip('New item from a photo'));
    await tap(tester, find.text('World'));
    expect(find.byType(UploadCard), findsNothing);
    expect(find.text('Uploading…'), findsOneWidget);
    await details(tester, 'Kitchen');
    await tap(tester, find.text('Add photo'));
    // One on the item, and one for what is elsewhere.
    expect(find.text('Uploading…'), findsNWidgets(2));
    stalled.complete();
    // One round trip after another.
    for (var i = 0; i < 5; i++) {
      await settle(tester);
    }
    expect(find.text('Uploading…'), findsNothing);
    expect(server.records[3]['Artifacts'], [
      {'ID': 101},
    ]);
  });

  testWidgets('a reference number in use can’t be saved', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('New item'));
    await tester.enterText(field('Reference number'), 'CZM1');
    await tester.pump();
    expect(find.text('Already in use'), findsOneWidget);
    await tap(tester, find.text('Save'));
    expect(server.writes, isEmpty);
  });

  testWidgets('asks before discarding changes only', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('New item'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsNothing);

    await tap(tester, find.byTooltip('New item'));
    await tester.enterText(field('Name'), 'Drill');
    await tester.pump();
    // As a browser's Back does.
    router.setNewRoutePath({'r': '1'});
    await tester.pumpAndSettle();
    expect(router.query, isEmpty);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tap(tester, find.text('Keep editing'));
    expect(field('Drill'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Discard'));
    expect(find.text('Save'), findsNothing);
    expect(server.writes, isEmpty);
  });

  testWidgets('AI suggestions change nothing until used', (tester) async {
    tester.view.physicalSize = const Size(700, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(
      tester,
      before: () => server.records.last['Artifacts'] = [
        {'ID': 7},
      ],
    );
    await details(tester, 'Kitchen');
    await tap(tester, find.text('Edit'));
    await tap(tester, find.text('Suggest with AI'));
    expect(find.textContaining('Looking at the photo'), findsOneWidget);
    server
      ..suggestion = {
        'status': 'ready',
        'name': 'Sink',
        'description': 'Steel',
        'quantity': 1,
      }
      ..socket.incoming.add('suggestion_progress:3:artifact:7');
    await tester.pumpAndSettle();
    expect(find.textContaining('Looking at the photo'), findsNothing);
    List<String> values() => [
      for (final e in tester.widgetList<EditableText>(
        find.byType(EditableText),
      ))
        e.controller.text,
    ];
    final before = values();
    expect(before, contains('Kitchen'));
    for (final text in ['Sink', 'Steel', '1']) {
      expect(before, isNot(contains(text)));
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text('Before'), findsNWidgets(3));
    expect(find.text('Kitchen'), findsNWidgets(2));
    expect(find.text('Blank'), findsNWidgets(2));

    await tap(tester, find.text('Use').first);
    expect(values(), containsAll(['Sink']));
    expect(values(), isNot(contains('Steel')));
    await tap(tester, find.text('Use all'));
    expect(values(), containsAll(['Sink', 'Steel', '1']));
    expect(find.text('AI suggestions'), findsNothing);

    await tap(tester, find.text('Suggest with AI'));
    expect(find.text('The AI suggests no changes'), findsOneWidget);
    await tester.enterText(field('Sink'), 'Tap');
    await tester.pump();
    await tap(tester, find.text('Dismiss'));
    expect(find.text('AI suggestions'), findsNothing);
    expect(values(), contains('Tap'));
    expect(server.writes, isEmpty);
  });

  testWidgets('AI looks at a photo not saved yet', (tester) async {
    await open(tester);
    server.suggestion = {'name': 'Sink', 'description': ''};
    await tap(tester, find.byTooltip('New item'));
    await tap(tester, find.text('Choose photos'));
    await tap(tester, find.text('Suggest with AI'));
    expect(server.writes, ['POST /api/suggest <photo>']);
    expect(field('Sink'), findsNothing);
    await tap(tester, find.text('Use'));
    expect(field('Sink'), findsOneWidget);
  });

  testWidgets('a suggestion stands in for a missing name', (tester) async {
    await open(
      tester,
      before: () {
        server.suggestion = {'status': 'ready', 'name': 'Sink'};
        server.records.addAll([
          {
            'ID': 5,
            'Artifacts': [
              {'ID': 7},
            ],
          },
          {
            'ID': 6,
            'ExcludeFromSuggestionSearch': true,
            'Artifacts': [
              {'ID': 8},
            ],
          },
        ]);
      },
    );
    expect(find.text('Sink'), findsOneWidget);
    expect(find.text('#6'), findsOneWidget);
    expect(find.text('#5'), findsNothing);
  });

  testWidgets('a box without a name goes by the AI’s for its contents', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(
      tester,
      before: () => server
        ..suggestion = {'status': 'ready', 'name': 'Photographed'}
        ..names = {
          5: {'status': 'ready', 'name': 'Camping Gear'},
          7: {'status': 'pending'},
          11: {'status': 'ready', 'name': 'Unwanted'},
          13: {'status': 'ready', 'name': 'Unneeded'},
        }
        ..records.addAll([
          {'ID': 5, 'ReferenceNumber': 'CZM5'},
          {'ID': 6, 'ParentID': 5, 'Title': 'Tent'},
          {'ID': 7, 'ReferenceNumber': 'CZM7'},
          {'ID': 8, 'ParentID': 7, 'Title': 'Rope'},
          // Nothing in it to go by, but it has a photo.
          {
            'ID': 9,
            'Artifacts': [
              {'ID': 7},
            ],
          },
          {'ID': 10, 'ParentID': 9},
          {
            'ID': 11,
            'ReferenceNumber': 'CZM11',
            'ExcludeFromSuggestionSearch': true,
          },
          {'ID': 12, 'ParentID': 11, 'Title': 'Rope'},
          {'ID': 13, 'Title': 'Shelf'},
          {'ID': 14, 'ParentID': 13, 'Title': 'Rope'},
        ]),
    );
    for (final name in [
      'CZM5 · Camping Gear', 'CZM7', 'Photographed', 'CZM11', 'Shelf', //
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('Generating…'), findsOneWidget);

    server
      ..names![7] = {'status': 'ready', 'name': 'Ropes'}
      ..socket.incoming.add('suggestion_progress:0:record:7');
    await tester.pumpAndSettle();
    expect(find.text('CZM7 · Ropes'), findsOneWidget);
    expect(find.text('Generating…'), findsNothing);

    // Something new at any depth has it named again, by its old name until then.
    server
      ..names![5] = {'status': 'stale', 'name': 'Camping Gear'}
      ..records.add({'ID': 15, 'ParentID': 6, 'Title': 'Peg'})
      ..socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('CZM5 · Camping Gear'), findsOneWidget);
    expect(find.text('Generating…'), findsOneWidget);

    // Emptied, it has nothing to go by.
    server
      ..records.removeWhere((r) => [6, 15].contains(r['ID']))
      ..socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('CZM5'), findsOneWidget);
    expect(find.text('Generating…'), findsNothing);
  });

  testWidgets('goes by photos where the server can’t name boxes', (
    tester,
  ) async {
    await open(
      tester,
      before: () => server
        ..names = null
        ..suggestion = {'status': 'ready', 'name': 'Photographed'}
        ..records.addAll([
          {
            'ID': 5,
            'Artifacts': [
              {'ID': 7},
            ],
          },
          {'ID': 6, 'ParentID': 5, 'Title': 'Tent'},
        ]),
    );
    expect(find.text('Photographed'), findsOneWidget);
  });

  testWidgets('names a box from its contents while editing', (tester) async {
    await open(
      tester,
      before: () => server.records.addAll([
        {'ID': 5, 'ReferenceNumber': 'CZM5'},
        {'ID': 6, 'ParentID': 5, 'Title': 'Tent'},
      ]),
    );
    await details(tester, 'CZM5');
    await tap(tester, find.text('Edit'));
    expect(find.text('Suggest with AI'), findsNothing);
    await tap(tester, find.text('Name from contents'));
    expect(
      find.text('No suggestion: nothing in it has a name'),
      findsOneWidget,
    );
    server.names![5] = {'status': 'stale', 'name': 'Old'};
    await tap(tester, find.text('Name from contents'));
    expect(find.textContaining('Looking at what is in it'), findsOneWidget);
    expect(find.text('Old'), findsNothing);
    server
      ..names![5] = {'status': 'ready', 'name': 'Camping Gear'}
      ..socket.incoming.add('suggestion_progress:3:record:5');
    await settle(tester);
    expect(find.text('Camping Gear'), findsOneWidget);
    expect(server.writes, isEmpty);
    await tap(tester, find.text('Use'));
    await tap(tester, find.text('Save'));
    expect(
      server.records.firstWhere((r) => r['ID'] == 5)['Title'],
      'Camping Gear',
    );
  });

  testWidgets('says when the AI is still working on a name', (tester) async {
    await open(
      tester,
      before: () => server.records.addAll([
        {
          'ID': 5,
          'Artifacts': [
            {'ID': 7},
          ],
        },
        // Nothing to suggest from.
        {'ID': 6},
        // Named already.
        {
          'ID': 8,
          'Title': 'Lamp',
          'Artifacts': [
            {'ID': 9},
          ],
        },
      ]),
    );
    expect(find.text('Generating…'), findsOneWidget);
    expect(find.text('#5'), findsNothing);
    expect(find.text('#6'), findsOneWidget);
    server
      ..suggestion = {'status': 'ready', 'name': 'Sink'}
      ..socket.incoming.add('suggestion_progress:3:artifact:7');
    await tester.pumpAndSettle();
    expect(find.text('Generating…'), findsNothing);
    expect(find.text('Sink'), findsOneWidget);
    // Another photo makes it stale, but the old name serves until there is a newer one.
    server.suggestion = {'status': 'stale'};
    server.records.firstWhere((r) => r['ID'] == 5)['Artifacts'] = [
      {'ID': 7},
      {'ID': 10},
    ];
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Sink'), findsOneWidget);
    expect(find.text('Generating…'), findsOneWidget);
    await tester.ensureVisible(find.text('Sink'));
    await tester.pumpAndSettle();
    await details(tester, 'Sink');
    expect(find.text('AI suggests: Sink (generating again…)'), findsOneWidget);
    server
      ..suggestion = {'status': 'ready', 'name': 'Basin'}
      ..socket.incoming.add('suggestion_progress:4:artifact:7');
    await tester.pumpAndSettle();
    expect(find.text('AI suggests: Basin'), findsOneWidget);
    expect(find.text('Basin'), findsOneWidget);
    expect(find.text('Generating…'), findsNothing);
  });

  testWidgets('says why the AI failed, and has it try again', (tester) async {
    tester.view.physicalSize = const Size(700, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(
      tester,
      before: () => server
        ..suggestion = {'status': 'failed', 'error': 'Out of memory'}
        ..records.add({
          'ID': 5,
          'Artifacts': [
            {'ID': 7},
          ],
        }),
    );
    expect(find.text('Generating…'), findsNothing);
    expect(find.text('AI failed'), findsOneWidget);
    await details(tester, '#5');
    expect(find.text('The AI failed: Out of memory'), findsOneWidget);

    server.failing.add('POST /api/artifact/7/suggestion');
    await tap(tester, find.text('Retry'));
    expect(find.text('The AI failed: Broken'), findsOneWidget);

    server
      ..failing.clear()
      ..writes.clear()
      ..suggestion = {'status': 'pending'};
    await tap(tester, find.text('Retry'));
    expect(server.writes, ['POST /api/artifact/7/suggestion']);
    expect(find.text('The AI is looking at it…'), findsOneWidget);
    expect(find.textContaining('AI failed'), findsNothing);

    server
      ..suggestion = {'status': 'ready', 'name': 'Sink'}
      ..socket.incoming.add('suggestion_progress:3:artifact:7');
    await tester.pumpAndSettle();
    expect(find.text('AI suggests: Sink'), findsOneWidget);
    expect(find.text('The AI is looking at it…'), findsNothing);
  });

  testWidgets('asking again while editing has a failed one retried', (
    tester,
  ) async {
    await open(
      tester,
      before: () => server.records.last['Artifacts'] = [
        {'ID': 7},
      ],
    );
    server.suggestion = {'status': 'failed', 'error': 'Out of memory'};
    await details(tester, 'Kitchen');
    await tap(tester, find.text('Edit'));
    await tap(tester, find.text('Suggest with AI'));
    expect(find.text('No suggestion: Out of memory'), findsOneWidget);
    expect(server.writes, isEmpty);
    server.suggestion = {'status': 'pending'};
    await tap(tester, find.text('Suggest with AI'));
    expect(server.writes, ['POST /api/artifact/7/suggestion']);
    expect(find.textContaining('Looking at the photo'), findsOneWidget);
  });

  testWidgets('moves here what looks like a photo', (tester) async {
    await open(tester, link: {'r': '1'}, before: () => server.hits = [3, 4]);
    await tap(tester, find.byIcon(Icons.move_to_inbox));
    Future<void> photograph() async {
      await tap(tester, find.byTooltip('Search by photo').last);
      await tap(tester, find.text('Take photo'));
      for (var i = 0; i < 3; i++) {
        await settle(tester);
      }
    }

    await photograph();
    expect(picker.sources, [ImageSource.camera]);
    expect(find.text('What looks like this'), findsOneWidget);
    expect(find.text('In Garage › Tool box'), findsOneWidget);
    await tap(tester, find.text('Kitchen'));
    expect(server.records.last['ParentID'], 1);
    // The rest stay, as there may be more of them.
    expect(find.text('Iron'), findsOneWidget);

    // Typing goes back to words.
    await tester.enterText(find.byType(EditableText).last, 'garage');
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(find.text('What looks like this'), findsNothing);

    server.searchStatus = 500;
    await photograph();
    expect(find.textContaining('Couldn’t search by photo'), findsOneWidget);
    expect(find.text('Moved just now'), findsOneWidget);
  });

  testWidgets('moves, and undoes it', (tester) async {
    await open(tester, link: {'r': '1'});
    await details(tester, 'Tool box');
    await tap(tester, find.text('Move'));
    // Not into itself or what it holds.
    expect(find.widgetWithText(ListTile, 'Iron'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Tool box'), findsNothing);
    await tester.enterText(field('Name or number'), 'kitch');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.text('Moved Tool box to Kitchen'), findsOneWidget);
    // It is what shows.
    expect(find.textContaining('Back to'), findsNothing);
    await tap(tester, find.text('Undo'));
    expect(server.writes, [
      'PATCH /api/record/2 {"ParentID":4}',
      'PATCH /api/record/2 {"ParentID":1}',
    ]);
    expect(find.text('Tool box'), findsOneWidget);
    // The snack bar's own clean-up must not outlast the test.
    await settle(tester);
  });

  testWidgets('moving what shows offers the way back', (tester) async {
    await open(tester, link: {'r': '2'}, before: () => recentHomes.add(4));
    await tap(tester, find.byTooltip('About Tool box'));
    await tap(tester, find.text('Move'));
    await tap(tester, find.widgetWithText(ListTile, 'Kitchen'));
    expect(find.text('Undo'), findsOneWidget);
    await tap(tester, find.text('Back to Garage'));
    expect(router.query, {'r': '1'});
    expect(find.text('Undo'), findsNothing);
    await settle(tester);
  });

  testWidgets('offers first where things were last moved to', (tester) async {
    await open(
      tester,
      link: {'r': '1'},
      before: () => recentHomes.addAll([99, 3, 1, 4]),
    );
    List<String?> offered() => [
      for (final t in tester.widgetList<ListTile>(find.byType(ListTile)))
        (t.title! as Text).data,
    ];
    await details(tester, 'Tool box');
    await tap(tester, find.text('Move'));
    // Not what is gone, what is inside it, nor first where it is now.
    expect(offered(), ['Kitchen', 'World', 'Garage · #CZM1']);
    // Typing finds as ever.
    await tester.enterText(field('Name or number'), 'gar');
    await settle(tester);
    expect(offered(), ['Garage · #CZM1']);
    await tester.enterText(field('Name or number'), '');
    await settle(tester);
    await tap(tester, find.widgetWithText(ListTile, 'Kitchen'));
    expect(server.writes, ['PATCH /api/record/2 {"ParentID":4}']);
    expect(recentHomes, [4, 99, 3]);
    await settle(tester);
  });

  for (final (found, want) in [(4, 4), (null, null)]) {
    testWidgets('a scan that finds $found picks $want', (tester) async {
      int? to;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => to = await Navigator.push<int>(
                context,
                MaterialPageRoute(
                  builder: (_) => MovePage(
                    record: const Record(id: 3, title: 'Iron'),
                    inventory: Inventory(const []),
                    scan: () async => found,
                  ),
                ),
              ),
              child: const Text('Start'),
            ),
          ),
        ),
      );
      await tap(tester, find.text('Start'));
      await tap(tester, find.text('Scan label'));
      expect(to, want);
      // Backing out of the camera leaves the list to pick from.
      expect(
        find.text('Move Iron'),
        want == null ? findsOneWidget : findsNothing,
      );
    });
  }

  for (final (scanned, want) in [('CZM18', 'CZM18'), (null, 'old')]) {
    testWidgets('scanning $scanned leaves the number $want', (tester) async {
      server = FakeServer();
      final session = Session(
        Uri.parse('https://box.example'),
        saveToken: (_) async {},
        client: MockClient(server.answer),
      );
      final store = RecordStore(session.api, connect: (_) => server.socket);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: EditPage(store: store, scan: () async => scanned),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(field('Reference number'), 'old');
      await tap(tester, find.byTooltip('Scan label'));
      expect(field(want), findsOneWidget);
    });
  }

  // Where the search is from, what it finds, and where that can be moved from there.
  for (final (place, found, offer) in [
    ('4', 3, 'Move to Kitchen'),
    ('1', 3, 'Move to Garage'),
    // It is there already, is there itself, or holds it.
    ('2', 3, null),
    ('2', 2, null),
    ('2', 1, null),
  ]) {
    testWidgets('a search in $place that finds $found offers $offer', (
      tester,
    ) async {
      await open(
        tester,
        link: {'r': place, 'q': 'thing'},
        before: () => server.hits = [found],
      );
      await tester.longPress(find.byType(RecordCard));
      await tester.pumpAndSettle();
      expect(find.text('Move'), findsOneWidget);
      if (offer == null) {
        expect(find.textContaining('Move to'), findsNothing);
        return;
      }
      await tap(tester, find.text(offer));
      expect(server.writes, ['PATCH /api/record/$found {"ParentID":$place}']);
      await tap(tester, find.text('Back to Tool box'));
      expect(router.query, {'r': '2'});
      await settle(tester);
    });
  }

  testWidgets('deleting the container showing goes up', (tester) async {
    await open(tester, link: {'r': '2'});
    await tap(tester, find.byTooltip('About Tool box'));
    await tap(tester, find.text('Delete'));
    expect(
      find.text('This can’t be undone. What is inside moves to Garage.'),
      findsOneWidget,
    );
    await tap(tester, find.text('Cancel'));
    expect(server.writes, isEmpty);
    await tap(tester, find.byTooltip('About Tool box'));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.text('Delete').last);
    expect(server.writes, ['DELETE /api/record/2']);
    expect(router.query, {'r': '1'});
    expect(find.textContaining('There is no record'), findsNothing);
  });

  testWidgets('a quick photo survives a failure', (tester) async {
    await open(tester, link: {'r': '1'});
    server.failing.add('POST /api/artifact');
    await tap(tester, find.byTooltip('New item from a photo'));
    expect(find.text('Couldn’t add the photo: Broken'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    server.failing.clear();
    await tap(tester, find.text('Retry'));
    expect(find.text('Added to Garage'), findsOneWidget);
    expect(picker.sources, [ImageSource.camera]);
    expect(body(server.writes.last), containsPair('Artifacts', [100]));
    expect(body(server.writes.last), containsPair('ParentID', 1));
    await settle(tester);
  });

  testWidgets('photos taken as the app was closed are offered', (tester) async {
    await open(tester, before: () => picker.lost = [picker.photo]);
    await settle(tester);
    expect(find.text('New item'), findsOneWidget);
    expect(find.byTooltip('Remove photo'), findsOneWidget);
  });

  testWidgets('finds similar items, and Back returns', (tester) async {
    await open(
      tester,
      before: () => server.records.last['Artifacts'] = [
        {'ID': 7},
      ],
    );
    await details(tester, 'Kitchen');
    await tap(tester, find.text('Find similar'));
    expect(find.text('Items that look like Kitchen'), findsOneWidget);
    expect(find.text('Iron'), findsOneWidget);
    expect(find.text('Meaning'), findsNothing);
    expect(server.searches, [
      {'similar': '4'},
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Garage'), findsOneWidget);
    expect(find.textContaining('look like'), findsNothing);
  });

  testWidgets('results start at the top, and Back returns to the item', (
    tester,
  ) async {
    await open(
      tester,
      before: () {
        server.records = [
          for (var i = 1; i <= 60; i++)
            {
              'ID': i,
              'Title': 'Item $i',
              'Artifacts': [
                {'ID': i},
              ],
            },
        ];
        server.hits = [for (var i = 1; i <= 60; i++) i];
      },
    );
    Future<void> scrollTo40() async {
      await tester.dragUntilVisible(
        find.text('Item 40'),
        find.byType(CustomScrollView),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
    }

    await scrollTo40();
    await details(tester, 'Item 40');
    await tap(tester, find.text('Find similar'));
    expect(find.text('Item 1').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Item 40').hitTestable(), findsOneWidget);

    router.open({'q': 'item'});
    await tester.pumpAndSettle();
    await scrollTo40();
    await tap(tester, find.text('Meaning'));
    expect(find.text('Item 1').hitTestable(), findsOneWidget);
  });

  testWidgets('searches by photo', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('Search by photo'));
    await tap(tester, find.text('Choose photo'));
    expect(server.writes, ['POST /api/search/image <photo>']);
    expect(find.text('Items that look like your photo'), findsOneWidget);
    expect(find.text('Iron'), findsOneWidget);
    await tap(tester, find.text('Clear'));
    expect(find.text('Garage'), findsOneWidget);
  });

  testWidgets('results show changes, and leave a filter they stop matching', (
    tester,
  ) async {
    await open(tester, link: {'q': 'iron'});
    server.records[2]['Title'] = 'Flat iron';
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Flat iron'), findsOneWidget);

    router.replace({'q': 'filter:missing-image'});
    await tester.pumpAndSettle();
    expect(find.text('Kitchen'), findsOneWidget);
    server.records.last['Artifacts'] = [
      {'ID': 7},
    ];
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Kitchen'), findsNothing);
    expect(find.text('Garage'), findsWidgets);
  });

  for (final (width, photos, dialog, large) in [
    (400.0, 2, false, false),
    (900.0, 0, true, false),
    (900.0, 1, true, true),
    (900.0, 2, true, true),
    (1200.0, 0, false, false),
    (1200.0, 2, false, true),
  ]) {
    testWidgets('details $width wide with $photos photos', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(
        tester,
        before: () => server.records.last['Artifacts'] = [
          for (var i = 0; i < photos; i++) {'ID': 7 + i},
        ],
      );
      await details(tester, 'Kitchen');
      expect(find.byType(Dialog), dialog ? findsOneWidget : findsNothing);
      expect(
        find.byTooltip('View full size'),
        large ? findsOneWidget : findsNothing,
      );
      expect(find.text('Edit'), findsOneWidget);
      // Narrowing the window mustn't break an open one. Those beside the list give way to it.
      tester.view.physicalSize = const Size(400, 700);
      await tester.pumpAndSettle();
      expect(find.text('Edit'), width < 1000 ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [320.0, 1200.0]) {
    testWidgets('forms fit $width wide with large text', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await open(tester, link: {'r': '1'});
      await details(tester, 'Tool box');
      await tap(tester, find.text('Edit'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await details(tester, 'Tool box');
      await tap(tester, find.text('Move'));
      expect(tester.takeException(), isNull);
    });
  }
}
