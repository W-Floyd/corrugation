import 'package:corrugation/app_router.dart';
import 'package:corrugation/recents.dart';
import 'package:corrugation/session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late AppRouter router;
  late Session session;

  Future<void> open(
    WidgetTester tester, {
    Map<String, String> link = const {},
  }) async {
    server = FakeServer();
    recentPlaces.clear();
    (:session, :router) = await openHome(tester, server, link: link);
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

  for (final (what, stay, offered) in [
    ('passed through', const Duration(seconds: 1), false),
    ('stayed in', const Duration(seconds: 3), true),
    ('left the app from', null, true),
  ]) {
    testWidgets('a container $what is offered at the top: $offered', (
      tester,
    ) async {
      await open(tester, link: {'r': '2'});
      if (stay != null) {
        await tester.pump(stay);
      } else {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }
      router.open(const {});
      await tester.pumpAndSettle();
      final chip = find.widgetWithText(ActionChip, 'Tool box');
      expect(chip, offered ? findsOneWidget : findsNothing);
      if (!offered) return;
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(router.query, {'r': '2'});
      expect(chip, findsNothing);
    });
  }

  testWidgets('a container that is gone is not offered', (tester) async {
    await open(tester);
    recentPlaces.addAll([99, 1]);
    router.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(ActionChip), findsOneWidget);
  });

  for (final (button, query) in [
    ('Show in place', {'r': '2', 'i': '3'}),
    ('Open', {'r': '3'}),
  ]) {
    testWidgets('an empty record opens its details, then $button', (
      tester,
    ) async {
      await open(tester, link: {'r': '2'});
      await tester.tap(find.text('Iron'));
      await tester.pumpAndSettle();
      expect(find.text('In Garage › Tool box'), findsOneWidget);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(router.query, query);
    });
  }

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

  testWidgets('follows the server to another address, form and all', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byTooltip('New item'));
    await tester.pumpAndSettle();
    server.records.add({'ID': 5, 'Title': 'Attic'});
    server.hosts.clear();
    server.socket = FakeSocket();
    session.useAddress(Uri.parse('http://10.0.0.2:8083'));
    await tester.pumpAndSettle();
    expect(server.hosts, {'10.0.0.2'});
    expect(find.text('New item'), findsOneWidget);
    await back(tester);
    expect(find.text('Attic'), findsOneWidget);
    // Live updates come from there too.
    server.records.add({'ID': 6, 'Title': 'Shed'});
    server.socket.incoming.add('update');
    await tester.pumpAndSettle();
    expect(find.text('Shed'), findsOneWidget);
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
