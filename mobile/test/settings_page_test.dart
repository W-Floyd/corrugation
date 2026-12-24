import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  setUp(() => server = FakeServer());

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await openHome(tester, server);
    await tap(tester, find.byTooltip('Menu'));
    await tap(tester, find.text('Settings'));
  }

  Finder field(String label) => find.widgetWithText(TextFormField, label);
  Finder save() => find.widgetWithText(FilledButton, 'Save');

  /// What was saved, or null if nothing was.
  Object? sent() => server.writes.isEmpty
      ? null
      : jsonDecode(server.writes.single.split('/api/config/user ').last);

  // What was set, what is typed where, and what is saved, or null if there is nothing to.
  const edits = <(String, Map<String, Object?>, Map<String, String>, Object?)>[
    ('nothing', {'infinityTextModel': 'e5'}, {}, null),
    (
      'one, keeping the rest',
      {'infinityTextModel': 'e5', 'future': 1},
      {'Context size': '8192'},
      {'infinityTextModel': 'e5', 'future': 1, 'ollamaNumCtx': 8192},
    ),
    ('blank', {'infinityTextModel': 'e5'}, {'Text model': ' '}, {}),
    (
      'the same as the server’s',
      {'infinityTextModel': 'e5'},
      {'Text model': 'bge'},
      {},
    ),
    (
      'spaces around',
      {},
      {'Text model': ' e5 ', 'Before each search': 'find: '},
      {'infinityTextModel': 'e5', 'infinityTextQueryPrefix': 'find: '},
    ),
    ('zero', {}, {'Largest photo side': '0'}, {'ollamaImageMaxDim': 0}),
  ];
  for (final (name, before, typed, want) in edits) {
    testWidgets('saves $name', (tester) async {
      server.userConfig = {...before};
      await open(tester);
      for (final MapEntry(:key, :value) in typed.entries) {
        await tester.enterText(field(key), value);
      }
      await tester.pumpAndSettle();
      await tap(tester, save());
      expect(sent(), want);
      expect(tester.widget<FilledButton>(save()).onPressed, isNull);
    });
  }

  for (final (label, text) in [
    ('Context size', '511'),
    ('Most dimensions', '0'),
  ]) {
    testWidgets('refuses $label $text', (tester) async {
      await open(tester);
      await tester.enterText(field(label), text);
      await tester.pumpAndSettle();
      await tap(tester, save());
      expect(find.textContaining('At least '), findsOneWidget);
      expect(server.writes, isEmpty);
    });
  }

  testWidgets('chooses codes, a model and a prompt', (tester) async {
    await open(tester);
    expect(find.text('query: '), findsOneWidget);
    await tap(tester, find.text('Read the kinds the server does'));
    await tap(tester, find.text('EAN-13'));
    await tap(tester, find.byTooltip('Choose a model'));
    await tap(tester, find.text('llava'));
    await tap(tester, find.text('Start from the server’s prompt'));
    await tester.enterText(field('Prompt'), 'Name it. Be brief.');
    await tap(tester, save());
    expect(sent(), {
      'enabledBarcodeFormats': ['QR_CODE', 'EAN_13'],
      'ollamaVisionModel': 'llava',
      'ollamaSuggestPrompt': 'Name it. Be brief.',
    });

    // Let the message over the bottom of the page go.
    await tester.pump(const Duration(seconds: 5));
    server.writes.clear();
    await tap(tester, find.text('EAN-13'));
    await tap(tester, find.widgetWithText(FilterChip, 'QR Code'));
    expect(find.text('Codes in your photos won’t be read.'), findsOneWidget);
    await tap(tester, save());
    expect((sent()! as Map)['enabledBarcodeFormats'], isEmpty);

    // Let the message over the bottom of the page go.
    await tester.pump(const Duration(seconds: 5));
    server.writes.clear();
    await tap(tester, find.text('Read the kinds the server does'));
    await tap(tester, save());
    expect((sent()! as Map).keys, isNot(contains('enabledBarcodeFormats')));
  });

  testWidgets('a failed save keeps what was typed', (tester) async {
    server.failing.add('PUT /api/config/user');
    await open(tester);
    await tester.enterText(field('Text model'), 'e5');
    await tester.pumpAndSettle();
    await tap(tester, save());
    expect(find.text('Broken'), findsOneWidget);
    expect(find.text('e5'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Discard'));
    expect(field('Text model'), findsNothing);
  });

  testWidgets('leads to the server address even when loading fails', (
    tester,
  ) async {
    server.failing.add('GET /api/config/user');
    await open(tester);
    expect(find.textContaining('Broken'), findsOneWidget);
    expect(find.text('https://box.example'), findsOneWidget);
    server.failing.clear();
    await tap(tester, find.text('Retry'));
    expect(field('Text model'), findsOneWidget);
    await tap(tester, find.text('Server'));
    expect(find.text('Server address'), findsOneWidget);
  });

  testWidgets('rebuilds the index only when sure', (tester) async {
    await open(tester);
    await tap(tester, find.text('Rebuild search index'));
    await tap(tester, find.text('Cancel'));
    expect(server.writes, isEmpty);
    await tap(tester, find.text('Rebuild search index'));
    await tap(tester, find.text('Rebuild'));
    expect(server.writes, ['DELETE /api/embeddings/user']);
  });

  testWidgets('fits a narrow screen with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await open(tester);
    await tap(tester, find.text('Read the kinds the server does'));
    expect(tester.takeException(), isNull);
  });
}
