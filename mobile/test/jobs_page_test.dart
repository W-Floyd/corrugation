import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

Map<String, Object?> _index(int id, String type, int target, String status) => {
  'id': id,
  'jobType': type,
  'targetID': target,
  'status': status,
  'embedModel': 'bge',
  'username': 'ann',
};

void main() {
  late FakeServer server;
  setUp(() {
    server = FakeServer()
      ..jobs = {
        'embeddings': [
          _index(1, 'record', 3, 'processing'),
          _index(2, 'artifact', 7, 'pending'),
          _index(3, 'record', 99, 'pending'),
          {..._index(4, 'record', 4, 'failed'), 'errorMsg': 'Out of memory'},
          {..._index(5, 'record', 1, 'done'), 'durationMs': 1240},
        ],
        'suggestions': [
          {
            'id': 6,
            'artifactID': 7,
            'recordID': 4,
            'ollamaModel': 'llava',
            'status': 'done',
          },
          {
            'id': 7,
            'artifactID': 0,
            'recordID': 1,
            'ollamaModel': 'llava',
            'status': 'done',
          },
        ],
      };
    server.records.last['Artifacts'] = [
      {'ID': 7},
    ];
  });

  // Something spins for as long as a job is being worked on, so it never settles.
  Future<void> pass(
    WidgetTester tester, [
    Duration time = const Duration(milliseconds: 600),
  ]) async {
    await tester.pump();
    await tester.pump(time);
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what.hitTestable());
    await pass(tester);
  }

  Future<void> open(WidgetTester tester) async {
    await openHome(tester, server);
    for (final what in [
      find.byTooltip('Menu'),
      find.text('Settings'),
      find.text('AI activity'),
    ]) {
      await tap(tester, what);
    }
  }

  Finder chip(String label) => find.widgetWithText(FilterChip, label);

  double? progress(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value;

  testWidgets('shows progress as jobs finish', (tester) async {
    await open(tester);
    expect(find.text('3 to go'), findsOneWidget);
    expect(progress(tester), 0);
    for (final label in ['Working on 1', 'Waiting 2', 'Failed 1', 'Done 1']) {
      expect(chip(label), findsOneWidget);
    }
    expect(find.text('Iron'), findsOneWidget);
    // Once by its photo, and once by itself.
    expect(find.text('Kitchen'), findsNWidgets(2));
    expect(find.text('Item 99'), findsOneWidget);
    expect(
      find.textContaining('Out of memory', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Done · 1.2 s · bge', findRichText: true),
      findsOneWidget,
    );

    final jobs = server.jobs['embeddings']!;
    jobs.first['status'] = 'done';
    server.socket.incoming.add('embedding_progress:1:record:3');
    await pass(tester, const Duration(seconds: 1));
    expect(find.text('2 of 3 to go'), findsOneWidget);
    expect(progress(tester), closeTo(0.333, 0.001));

    // Without any message.
    for (final job in jobs) {
      job['status'] = 'done';
    }
    await pass(tester, const Duration(seconds: 5));
    expect(find.text('Nothing left to do'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('narrows down, cancels and clears', (tester) async {
    await open(tester);
    await tap(tester, chip('Waiting 2'));
    expect(find.text('Iron'), findsNothing);
    await tap(tester, find.byTooltip('Cancel').first);
    expect(server.writes, ['DELETE /api/embeddings/jobs/2']);
    expect(chip('Waiting 1'), findsOneWidget);
    await tap(tester, find.byTooltip('Menu'));
    await tap(tester, find.text('Clear failed'));
    expect(server.writes.last, 'DELETE /api/embeddings/jobs status=failed');
    expect(chip('Failed 0'), findsOneWidget);
    await tap(tester, find.text('Suggestions'));
    expect(chip('Done 2'), findsOneWidget);
    expect(
      find.textContaining('Done · llava', findRichText: true),
      findsNWidgets(2),
    );
    expect(find.byIcon(Icons.notes), findsOneWidget);
  });

  for (final admin in [false, true]) {
    testWidgets('${admin ? 'an admin' : 'nobody else'} sees everyone’s', (
      tester,
    ) async {
      server.admin = admin;
      await open(tester);
      final everyone = find.text('Everyone’s');
      expect(everyone, admin ? findsOneWidget : findsNothing);
      await tap(tester, find.byTooltip('Menu'));
      final restart = find.text('Restart stuck, everyone’s');
      expect(restart, admin ? findsOneWidget : findsNothing);
      if (!admin) return;
      await tap(tester, restart);
      expect(server.writes, ['POST /api/embeddings/jobs/reset']);
      await tap(tester, everyone);
      await tap(tester, find.byTooltip('Menu'));
      await tap(tester, find.text('Clear done, everyone’s'));
      expect(
        server.writes.last,
        'DELETE /api/embeddings/jobs status=done&all=true',
      );
    });
  }

  testWidgets('shows more on request', (tester) async {
    server.jobs['embeddings'] = [
      for (var i = 0; i < 60; i++) _index(i, 'record', 100 + i, 'done'),
    ];
    await open(tester);
    await tester.scrollUntilVisible(find.text('Show more of 60'), 500);
    await tap(tester, find.text('Show more of 60'));
    await tester.scrollUntilVisible(find.text('Item 159'), 500);
  });

  testWidgets('says what is wrong', (tester) async {
    server.failing.addAll([
      'GET /api/ollama/models',
      'GET /api/embeddings/jobs',
    ]);
    await open(tester);
    expect(find.text('Couldn’t load the jobs'), findsOneWidget);
    server.failing.remove('GET /api/embeddings/jobs');
    await pass(tester, const Duration(seconds: 5));
    expect(find.text('3 to go'), findsOneWidget);
    server.socket.incoming.add('embedding_server_offline');
    await pass(tester);
    expect(find.textContaining('indexer is offline'), findsOneWidget);
    await tap(tester, find.text('Suggestions'));
    expect(find.text('The AI isn’t answering: Broken'), findsOneWidget);
  });
}
