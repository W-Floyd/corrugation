import 'dart:ui';

import 'package:corrugation/code_tracker.dart';
import 'package:corrugation/label_camera.dart';
import 'package:flutter_test/flutter_test.dart';

/// A code 30 by 40, so 50 across, with its top left at [x], [y].
ScannedCode code(String text, double x, double y) => (
  text: text,
  corners: [
    Offset(x, y),
    Offset(x + 30, y),
    Offset(x + 30, y + 40),
    Offset(x, y + 40),
  ],
);

void main() {
  const frame = Size(1000, 800);
  late CodeTracker tracker;
  setUp(() => tracker = CodeTracker());

  // What a scan finds, and where it is looked for next.
  for (final (where, found, want) in [
    ('nowhere', <ScannedCode>[], <Rect>[]),
    (
      'round a code',
      [code('A', 200, 300)],
      [const Rect.fromLTRB(165, 265, 265, 375)],
    ),
    (
      'within the frame',
      [code('A', 0, 0), code('B', 970, 760)],
      [
        const Rect.fromLTRB(0, 0, 65, 75),
        const Rect.fromLTRB(935, 725, 1000, 800),
      ],
    ),
    (
      'at the edge for one that has left',
      [code('A', -500, 2000)],
      [const Rect.fromLTRB(0, 784, 16, 800)],
    ),
    (
      'once for one reported twice, twice for one on two sides of a box',
      [code('A', 200, 300), code('A', 205, 300), code('A', 600, 300)],
      [
        const Rect.fromLTRB(165, 265, 265, 375),
        const Rect.fromLTRB(565, 265, 665, 375),
      ],
    ),
  ]) {
    test('looks $where', () {
      tracker.add(found, Offset.zero);
      expect(tracker.windows(frame), want);
    });
  }

  test('expects codes, seen or not, to go on moving', () {
    tracker
      ..add([code('A', 200, 300), code('B', 500, 300)], Offset.zero)
      ..follow([code('A', 210, 300)]);
    expect(tracker.drift, const Offset(10, 0));
    expect(tracker.windows(frame), [
      const Rect.fromLTRB(185, 265, 285, 375),
      const Rect.fromLTRB(485, 265, 585, 375),
    ]);
  });

  test('places the codes of a late scan where they are by now', () {
    tracker.add([code('A', 200, 300)], Offset.zero);
    final then = tracker.drift;
    tracker
      ..follow([code('A', 210, 300)])
      ..follow([code('A', 220, 300)])
      ..follow([code('A', 220, 300)])
      ..add([code('A', 200, 300), code('B', 500, 300)], then);
    expect(tracker.windows(frame), [
      const Rect.fromLTRB(185, 265, 285, 375),
      const Rect.fromLTRB(485, 265, 585, 375),
    ]);
  });

  test('reports a code in two windows once', () {
    tracker.add([code('A', 200, 300), code('B', 250, 300)], Offset.zero);
    final seen = tracker.follow([
      code('A', 200, 300),
      code('B', 250, 300),
      code('A', 201, 300),
      code('B', 250, 300),
    ]);
    expect(seen.map((c) => c.text), ['A', 'B']);
  });

  test('gives up on a code missed 16 times in a row', () {
    tracker.add([code('A', 200, 300)], Offset.zero);
    for (var i = 0; i < 15; i++) {
      tracker.follow(const []);
    }
    expect(tracker.windows(frame), hasLength(1));
    tracker.follow(const []);
    expect(tracker.windows(frame), isEmpty);
  });
}
