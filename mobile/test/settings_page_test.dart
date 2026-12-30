import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    await tap(tester, find.text('Start from the server’s prompt').first);
    await tester.enterText(field('Prompt'), 'Name it. Be brief.');
    await tester.pump();
    await tap(tester, find.text('Start from the server’s prompt'));
    expect(find.text('Label it.'), findsWidgets);
    await tester.enterText(field('Prompt for naming a box'), 'Label it well.');
    await tap(tester, save());
    expect(sent(), {
      'enabledBarcodeFormats': ['QR_CODE', 'EAN_13'],
      'ollamaVisionModel': 'llava',
      'ollamaSuggestPrompt': 'Name it. Be brief.',
      'ollamaContentsPrompt': 'Label it well.',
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

  for (final (what, atStart, inSettings, offered) in [
    ('keeps from others what admins do', false, false, false),
    ('offers admins what they do', true, true, true),
    // As when it couldn’t be asked at the start.
    ('offers it to who turns out to be an admin', false, true, true),
  ]) {
    testWidgets(what, (tester) async {
      server.admin = atStart;
      await openHome(tester, server);
      server.admin = inSettings;
      await tap(tester, find.byTooltip('Menu'));
      await tap(tester, find.text('Settings'));
      expect(find.text('API keys'), findsOneWidget);
      for (final page in ['Server settings', 'Users']) {
        expect(find.text(page), offered ? findsOneWidget : findsNothing);
      }
    });
  }

  Future<void> openPage(WidgetTester tester, String page) async {
    server.admin = true;
    await open(tester);
    await tap(tester, find.text(page));
  }

  // What is typed where, what is tapped, and what that changes, or null if nothing. What is null
  // isn't sent.
  const serverEdits =
      <(String, Map<String, String>, List<String>, Map<String, Object?>?)>[
        ('nothing', {}, [], null),
        ('spaces', {'Text model': ' bge '}, [], {}),
        ('a model', {'Text model': 'e5'}, [], {'infinityTextModel': 'e5'}),
        (
          'blanks',
          {'Text model': '', 'Context size': '', 'Prompt': ''},
          [],
          {
            'infinityTextModel': '',
            'ollamaNumCtx': 0,
            'ollamaSuggestPrompt': '',
          },
        ),
        (
          'spaces that matter',
          {'Before each search': 'find: '},
          [],
          {'infinityTextQueryPrefix': 'find: '},
        ),
        (
          'dimensions',
          {'Most dimensions': '256'},
          [],
          {'maximumEmbeddingDimensions': 256},
        ),
        (
          'switches',
          {},
          ['Sign in with just a username', 'Index photos missing from search'],
          {
            'allowLocalUsernameLogin': true,
            'backfillArtifactEmbeddingsOnStart': true,
          },
        ),
        (
          'a switch put back',
          {},
          ['Sign in with just a username', 'Sign in with just a username'],
          null,
        ),
        (
          'codes',
          {},
          ['EAN-13', 'QR Code'],
          {
            'enabledBarcodeFormats': ['EAN_13'],
          },
        ),
        ('the log', {}, ['panic', 'debug'], {'logLevel': 'debug'}),
      ];
  for (final (name, typed, taps, want) in serverEdits) {
    testWidgets('changes for everyone $name', (tester) async {
      await openPage(tester, 'Server settings');
      for (final MapEntry(:key, :value) in typed.entries) {
        await tester.enterText(field(key), value);
      }
      await tester.pumpAndSettle();
      for (final what in taps) {
        await tap(tester, find.text(what).last);
      }
      // Meanwhile, by another admin.
      final now = server.serverConfig = {
        ...server.serverConfig,
        'infinityImageModel': 'clip',
      };
      await tap(tester, save());
      if (want == null) {
        expect(server.writes, isEmpty);
        return;
      }
      expect(server.writes, hasLength(1));
      expect(
        jsonDecode(server.writes.single.split('/api/config/global ').last),
        {...now, ...want},
      );
      expect(tester.widget<FilledButton>(save()).onPressed, isNull);
    });
  }

  testWidgets('takes back a limit on dimensions', (tester) async {
    server.serverConfig['maximumEmbeddingDimensions'] = 256;
    await openPage(tester, 'Server settings');
    await tester.enterText(field('Most dimensions'), '');
    await tester.pumpAndSettle();
    await tap(tester, save());
    expect(server.serverConfig, contains('infinityTextModel'));
    expect(server.serverConfig, isNot(contains('maximumEmbeddingDimensions')));
  });

  testWidgets('warns of what start-up options undo', (tester) async {
    await openPage(tester, 'Server settings');
    final warning = find.textContaining('Goes back to bge when');
    expect(warning, findsNothing);
    await tester.enterText(field('Text model'), 'e5');
    await tester.enterText(field('Context size'), '8192');
    await tester.pumpAndSettle();
    expect(find.textContaining('Goes back to'), findsOneWidget);
    expect(warning, findsOneWidget);
  });

  for (final (event, says) in [
    ('ollama_pull_complete', 'Downloaded llava:7b'),
    ('ollama_pull_failed', 'Couldn’t download llava:7b'),
  ]) {
    testWidgets('$event ends a download', (tester) async {
      await openPage(tester, 'Server settings');
      final model = find.widgetWithText(TextField, 'Download a model');
      await tester.enterText(model, ' llava:7b ');
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('Download'));
      expect(server.writes, ['POST /api/ollama/pull {"model":"llava:7b"}']);
      expect(tester.widget<TextField>(model).enabled, isFalse);
      // Another's.
      server.socket.incoming.add('ollama_pull_complete:llava');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(model).enabled, isFalse);
      server.socket.incoming.add('$event:llava:7b');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(model).enabled, isTrue);
      expect(find.text(says), findsOneWidget);
    });
  }

  for (final (title, missing, path) in [
    ('Items', '1 missing from search', 'records'),
    ('Photos', '2 missing from search', 'artifacts'),
    ('Suggestions', '3 photos without', 'suggestions'),
    ('Old index', '4 old-format entries to clear', 'legacy-embeddings'),
  ]) {
    testWidgets('catches up on $title', (tester) async {
      await openPage(tester, 'Server settings');
      final tile = find.widgetWithText(ListTile, missing);
      expect(find.descendant(of: tile, matching: find.text(title)), findsOne);
      await tap(
        tester,
        find.descendant(of: tile, matching: find.text('Start')),
      );
      expect(server.writes, ['POST /api/backfill/$path']);
    });
  }

  testWidgets('makes others admins, but doesn’t remove the user', (
    tester,
  ) async {
    await openPage(tester, 'Users');
    SwitchListTile user(String name) =>
        tester.widget(find.widgetWithText(SwitchListTile, name));
    expect(find.byType(SwitchListTile), findsNWidgets(2));
    expect(user('me').onChanged, isNull);
    await tap(tester, find.text('a/b c'));
    expect(server.writes, ['PUT /api/users/a%2Fb%20c/admin {"isAdmin":true}']);
    expect(user('a/b c').value, isTrue);
    server.failing.add('PUT /api/users/a%2Fb%20c/admin');
    await tap(tester, find.text('a/b c'));
    expect(find.text('Broken'), findsOneWidget);
    expect(user('a/b c').value, isTrue);
  });

  testWidgets('makes a key, shown once, and revokes it only when sure', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('API keys'));
    expect(find.text('No keys yet'), findsOneWidget);
    expect(find.text('https://box.example/openapi.yaml'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, ' cli ');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Create key'));
    expect(server.writes, ['POST /api/apikeys {"name":"cli","readOnly":true}']);
    expect(find.text('crg_abcdefghij'), findsOneWidget);
    // Neither Back nor a tap beside it loses the key.
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('crg_abcdefghij'), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tap(tester, find.text('Copy').last);
    expect(copied, 'crg_abcdefghij');
    await tap(tester, find.text('Done'));
    expect(find.text('crg_abcdefghij'), findsNothing);
    expect(
      find.text('crg_abcdef… · Read-only\nMade Tue, Dec 1 · never used'),
      findsOneWidget,
    );

    server.writes.clear();
    await tap(tester, find.text('Revoke'));
    await tap(tester, find.text('Cancel'));
    expect(server.writes, isEmpty);
    await tap(tester, find.text('Revoke'));
    await tap(tester, find.text('Revoke').last);
    expect(server.writes, ['DELETE /api/apikeys/9']);
    expect(find.text('No keys yet'), findsOneWidget);
  });

  for (final page in ['API keys', 'Server settings', 'Users']) {
    testWidgets('$page can be loaded again, and fits a narrow screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      server.keys = [
        {
          'id': 1,
          'name': 'a very long name for a key, with nowhere to go',
          'hint': 'crg_abcdef',
          'readOnly': false,
          'createdAt': '2026-12-01T12:00:00Z',
          'lastUsedAt': '2026-12-02T12:00:00Z',
        },
      ];
      final gets = {
        'API keys': '/api/apikeys',
        'Server settings': '/api/capabilities',
        'Users': '/api/users',
      };
      server.admin = true;
      await open(tester);
      server.failing.add('GET ${gets[page]}');
      await tap(tester, find.text(page));
      expect(find.textContaining('Broken'), findsOneWidget);
      server.failing.clear();
      await tap(tester, find.text('Retry'));
      expect(find.textContaining('Broken'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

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
