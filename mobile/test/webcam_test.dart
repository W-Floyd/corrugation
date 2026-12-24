import 'dart:async';
import 'dart:convert';

import 'package:corrugation/new_photo.dart';
import 'package:corrugation/webcam.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class FakeWebcam implements Webcam {
  final calls = <String>[];

  /// What opening fails with, first to last.
  final problems = <String>[];

  /// Holds up taking a photo.
  Completer<void>? shutter;

  @override
  final all = const [(id: 'a', name: 'Built-in'), (id: 'b', name: '')];

  @override
  String? chosen;

  @override
  Future<void> open([String? id]) async {
    calls.add('open ${id ?? 'last'}');
    if (problems.isNotEmpty) throw WebcamException(problems.removeAt(0));
    chosen = id ?? 'a';
  }

  @override
  Widget view() => const Text('live');

  @override
  Future<Uint8List> take() async {
    calls.add('take');
    await shutter?.future;
    return _pixel;
  }

  @override
  Future<Uint8List> turned(int quarters) async {
    calls.add('turn $quarters');
    return Uint8List.fromList([quarters]);
  }

  @override
  void close() => calls.add('close');
}

void main() {
  late FakeWebcam webcam;
  late List<NewPhoto?> got;

  setUp(() {
    webcam = FakeWebcam();
    got = [];
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got.add(
              await Navigator.push<NewPhoto>(
                context,
                MaterialPageRoute(builder: (_) => WebcamPage(webcam: webcam)),
              ),
            ),
            child: const Text('Start'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
  }

  const enter = LogicalKeyboardKey.enter;
  const r = LogicalKeyboardKey.keyR;
  const c = LogicalKeyboardKey.keyC;
  const esc = LogicalKeyboardKey.escape;

  // The keys, or buttons, what is asked of the camera, and the photo's bytes.
  for (final (steps, calls, photo)
      in <(List<Object>, List<String>, List<int>?)>[
        ([enter, enter], ['take'], _pixel),
        (['Take photo', 'Use photo'], ['take'], _pixel),
        ([enter, r, enter], ['take', 'turn 1'], [1]),
        (
          ['Take photo', 'Rotate', 'Rotate', 'Rotate', 'Use photo'],
          ['take', 'turn 3'],
          [3],
        ),
        // All the way round is as it was.
        ([enter, r, r, r, r, enter], ['take'], _pixel),
        // Another photo starts unturned.
        ([enter, r, c, enter, enter], ['take', 'take'], _pixel),
        ([enter, 'Retake', enter, enter], ['take', 'take'], _pixel),
        // They mean nothing before there is a photo.
        ([r, c, enter, enter], ['take'], _pixel),
        ([esc], [], null),
        ([enter, esc], ['take'], null),
      ]) {
    testWidgets(
      steps.map((s) => s is LogicalKeyboardKey ? s.keyLabel : s).join(', '),
      (tester) async {
        await open(tester);
        for (final step in steps) {
          step is LogicalKeyboardKey
              ? await tester.sendKeyEvent(step)
              : await tester.tap(
                  find.ancestor(
                    of: find.text('$step'),
                    matching: find.bySubtype<ButtonStyleButton>(),
                  ),
                );
          await tester.pumpAndSettle();
        }
        expect(webcam.calls, ['open last', ...calls, 'close']);
        expect([for (final p in got) p?.bytes], [photo]);
        if (photo != null) {
          expect(
            (got.single!.name, got.single!.type),
            ('photo.jpg', 'image/jpeg'),
          );
        }
      },
    );
  }

  testWidgets('holding Enter, or pressing it early, uses nothing unseen', (
    tester,
  ) async {
    await open(tester);
    final shutter = webcam.shutter = Completer();
    await tester.sendKeyEvent(enter);
    await tester.pump();
    await tester.sendKeyDownEvent(enter);
    shutter.complete();
    await tester.pumpAndSettle();
    await tester.sendKeyRepeatEvent(enter);
    await tester.sendKeyUpEvent(enter);
    await tester.pumpAndSettle();
    expect(got, isEmpty);
    await tester.sendKeyEvent(enter);
    await tester.pumpAndSettle();
    expect(got, hasLength(1));
    expect(webcam.calls, ['open last', 'take', 'close']);
  });

  testWidgets('says why it can’t open, and tries again', (tester) async {
    webcam.problems.add('No camera found');
    await open(tester);
    expect(find.text('No camera found'), findsOneWidget);
    expect(find.text('Take photo'), findsOneWidget, reason: 'only the title');
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No camera found'), findsNothing);
    expect(find.text('live'), findsOneWidget);
    expect(webcam.calls, ['open last', 'open last']);
  });

  testWidgets('switches cameras', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Choose a camera'));
    await tester.pumpAndSettle();
    expect(find.text('Built-in'), findsOneWidget);
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Camera 2'),
    );
    await tester.pumpAndSettle();
    expect(webcam.calls, ['open last', 'open b']);
  });
}
