import 'package:corrugation/finder_page.dart';
import 'package:corrugation/place.dart';
import 'package:corrugation/record_store.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'fake_server.dart';

void main() {
  testWidgets('starts on an item, opens it, and can look for another', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      // The camera, denied.
      (_) async => {1: 0},
    );
    final server = FakeServer();
    final session = Session(
      Uri.parse('https://box.example'),
      token: 'tok',
      saveToken: (_) async {},
      client: MockClient(server.answer),
    );
    final store = RecordStore(session.api, connect: (_) => server.socket);
    addTearDown(store.dispose);
    await store.reload();

    Query? opened;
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
                  target: store.inventory![3],
                ),
              ),
            ),
            child: const Text('Start'),
          ),
        ),
      ),
    );
    // The camera view repaints for as long as it shows, so never settles.
    Future<void> tap(Finder what) async {
      await tester.tap(what);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await tap(find.text('Start'));
    expect(find.textContaining('In Garage › Tool box'), findsOneWidget);
    expect(find.widgetWithText(SearchBar, 'Iron'), findsOneWidget);

    await tap(find.byTooltip('Clear'));
    expect(find.text('Open'), findsNothing);
    await tester.enterText(find.byType(EditableText), 'iron');
    await tester.pump(const Duration(seconds: 1));
    await tap(find.widgetWithText(ListTile, 'Iron'));
    await tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(opened, {'r': '2', 'i': '3'});
  });
}
