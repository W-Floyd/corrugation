import 'package:corrugation/look_alikes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ms = Duration(milliseconds: 1);

  test('spots fade in, glide, and fade out', () {
    final seen = LookAlikes()
      ..tick(Duration.zero)
      ..show(const [Offset(100, 100)]);
    final spot = seen.spots.single;
    expect(spot.opacity, 0);
    seen.tick(ms * 75);
    expect(spot.opacity, closeTo(0.5, 0.001));
    seen
      ..tick(ms * 200)
      ..show(const [Offset(140, 100)])
      ..tick(ms * 260);
    expect(seen.spots.single, same(spot));
    // One time constant of the way there.
    expect(spot.at.dx, closeTo(125.28, 0.01));
    seen.show(const []);
    expect(seen.any, isFalse);
    seen.tick(ms * 300);
    expect(seen.spots, [spot]);
    seen.tick(ms * 1000);
    expect(seen.spots, isEmpty);
  });

  test('spots keep their identity when their order changes', () {
    final seen = LookAlikes()..show(const [Offset(0, 0), Offset(300, 0)]);
    final [a, b] = seen.spots;
    seen.show(const [Offset(290, 0), Offset(10, 0), Offset(600, 0)]);
    expect(seen.spots.take(2), [b, a]);
    expect(seen.spots, hasLength(3));
  });
}
