import 'package:corrugation/bring_page.dart';
import 'package:corrugation/record_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).last, text);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  /// Opens the page for Garage, which holds Tool box, which holds Iron.
  Future<void> open(WidgetTester tester) async {
    server = FakeServer()..hits = [];
    await openHome(tester, server, link: {'r': '1'});
    await tap(tester, find.byIcon(Icons.move_to_inbox));
    expect(find.text('Move items to Garage'), findsOneWidget);
  }

  Object? parentOf(int id) =>
      server.records.singleWhere((r) => r['ID'] == id)['ParentID'];

  testWidgets('moves one thing after another, and back', (tester) async {
    await open(tester);
    await type(tester, 'iron');
    expect(find.text('In Garage › Tool box'), findsOneWidget);
    await tap(tester, find.text('Iron'));
    expect(parentOf(3), 1);
    expect(find.text('Moved here'), findsOneWidget);
    // Typing goes on to the next one.
    final text = tester
        .widget<EditableText>(find.byType(EditableText).last)
        .controller;
    expect(text.selection.textInside(text.text), 'iron');

    await type(tester, 'kit');
    await tap(tester, find.text('Kitchen'));
    expect(parentOf(4), 1);
    await tap(tester, find.byTooltip('Clear'));
    expect(find.text('Moved just now'), findsOneWidget);
    expect(find.text('Moved here'), findsNWidgets(2));

    // To the container, and to the top level.
    await tap(tester, find.text('Undo').last);
    await tap(tester, find.text('Undo'));
    expect(parentOf(3), 2);
    expect(parentOf(4), null);
    expect(find.text('Moved here'), findsNothing);
  });

  testWidgets('finds by number, and by what the server knows', (tester) async {
    server = FakeServer();
    await open(tester);
    server
      ..records.add({'ID': 5, 'Title': 'Lamp', 'ReferenceNumber': 'A7'})
      ..hits = [4]
      ..socket.incoming.add('update');
    await tester.pumpAndSettle();
    await type(tester, 'a7');
    expect(find.text('In World'), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.textContaining('Lamp')).dy,
      lessThan(tester.getTopLeft(find.text('Kitchen')).dy),
    );
    expect(server.searches.last.containsKey('parentID'), isFalse);

    server.searchStatus = 500;
    await type(tester, 'lamp');
    expect(find.textContaining('Lamp'), findsOneWidget);
    expect(find.text('Smart search unavailable'), findsOneWidget);
  });

  testWidgets('leaves what can’t be moved', (tester) async {
    server = FakeServer()..hits = [];
    await openHome(tester, server, link: {'r': '2'});
    await tap(tester, find.byIcon(Icons.move_to_inbox));
    // The page's own container isn't offered.
    await type(tester, 'tool');
    expect(find.text('No matches'), findsOneWidget);
    for (final (query, why) in [
      ('garage', 'Tool box is inside it'),
      ('iron', 'Here already'),
    ]) {
      await type(tester, query);
      await tap(tester, find.text(why));
    }
    expect(server.writes, isEmpty);
  });

  testWidgets('says when a move fails', (tester) async {
    await open(tester);
    server.failing.add('PATCH /api/record/4');
    await type(tester, 'kit');
    await tap(tester, find.text('Kitchen'));
    expect(find.text('Couldn’t move Kitchen: Broken'), findsOneWidget);
    expect(find.text('In World'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets(
    'Enter moves the first',
    (tester) async {
      await open(tester);
      await type(tester, 'i');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(server.writes, hasLength(1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final (found, want) in [(3, 1), (null, 2)]) {
    testWidgets('scanning $found leaves Iron in $want', (tester) async {
      server = FakeServer();
      final (:session, router: _) = await openHome(tester, server);
      final store = RecordStore(session.api, connect: (_) => server.socket);
      addTearDown(store.dispose);
      await store.reload();
      await tester.pumpWidget(
        MaterialApp(
          home: BringPage(
            store: store,
            here: 1,
            nameOf: (r) => r.name,
            names: store,
            scan: () async => found,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('Scan its label'));
      expect(parentOf(3), want);
      expect(find.text('Undo'), found == null ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('B opens it, but not at the top level', (tester) async {
    server = FakeServer();
    final (session: _, :router) = await openHome(tester, server);
    expect(find.byTooltip('Move items here'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(find.byType(BringPage), findsNothing);
    router.open({'r': '1'});
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(find.byType(BringPage), findsOneWidget);
  });
}
