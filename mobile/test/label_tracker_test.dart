import 'dart:ui';

import 'package:corrugation/label_link.dart';
import 'package:corrugation/label_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

const a = LabelLink.ref('a');
const b = LabelLink.ref('b');

Detection at(LabelLink link, double x, [double y = 0]) => Detection(link, [
  Offset(x - 10, y - 10),
  Offset(x + 10, y - 10),
  Offset(x + 10, y + 10),
  Offset(x - 10, y + 10),
]);

Duration ms(int n) => Duration(milliseconds: n);

void main() {
  const projections = <(Offset, Size, Size, Offset)>[
    // Same shape: plain scale.
    (Offset(50, 100), Size(100, 200), Size(200, 400), Offset(100, 200)),
    // Tall view crops the frame's sides equally.
    (Offset(150, 200), Size(300, 400), Size(200, 400), Offset(100, 200)),
    (Offset(50, 0), Size(300, 400), Size(200, 400), Offset(0, 0)),
    // Wide view crops top and bottom.
    (Offset(0, 100), Size(300, 400), Size(300, 200), Offset(0, 0)),
  ];
  for (final (p, frame, view, want) in projections) {
    test('projectToView $p $frame $view', () {
      expect(projectToView(p, frame, view), want);
    });
  }

  test('survives a short dropout, then expires', () {
    final t = LabelTracker()..detect([at(a, 0)], ms(0));
    t.tick(ms(700));
    expect(t.labels, hasLength(1));
    t.tick(ms(701));
    expect(t.labels, isEmpty);
  });

  test('glides to the new position without overshooting', () {
    final t = LabelTracker()..detect([at(a, 0)], ms(0));
    t.tick(ms(0));
    t.detect([at(a, 100)], ms(0));
    var last = 0.0;
    for (var i = 1; i <= 30; i++) {
      t.tick(ms(i * 16));
      final x = t.labels.single.center.dx;
      expect(x, greaterThan(last));
      expect(x, lessThanOrEqualTo(100));
      last = x;
    }
    expect(last, closeTo(100, 0.1));
  });

  test('a label missed for a moment moves with the others', () {
    final t = LabelTracker()
      ..detect([at(a, 0), at(b, 100)], ms(0))
      ..detect([at(a, 30, 5)], ms(30))
      ..tick(ms(600));
    expect(t.labels.last.center.dx, closeTo(130, 0.1));
    expect(t.labels.last.center.dy, closeTo(5, 0.1));
  });

  test('the same label on two faces stays two tracks', () {
    final t = LabelTracker()
      ..detect([at(a, 0), at(a, 200)], ms(0))
      ..detect([at(a, 210), at(a, 10)], ms(50))
      ..tick(ms(600));
    expect([for (final l in t.labels) l.center.dx.round()], [10, 210]);
  });

  test('ignores detections without four corners', () {
    final t = LabelTracker()..detect([const Detection(a, [])], ms(0));
    expect(t.labels, isEmpty);
  });

  test('hitTest picks the nearest label in reach', () {
    final t = LabelTracker()..detect([at(a, 0), at(b, 60)], ms(0));
    expect(t.hitTest(const Offset(25, 0))?.link, a);
    expect(t.hitTest(const Offset(35, 0))?.link, b);
    expect(t.hitTest(const Offset(0, 300)), isNull);
  });
}
