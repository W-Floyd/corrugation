import 'dart:ui';

import 'package:corrugation/label_camera.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (picture, want) in const [
    (
      Size(300, 400),
      [Rect.fromLTWH(0, 0, 300, 300), Rect.fromLTWH(0, 100, 300, 300)],
    ),
    (
      Size(900, 400),
      [
        Rect.fromLTWH(0, 0, 400, 400),
        Rect.fromLTWH(250, 0, 400, 400),
        Rect.fromLTWH(500, 0, 400, 400),
      ],
    ),
    (Size(600, 600), [Rect.fromLTWH(0, 0, 600, 600)]),
  ]) {
    test('squares cover $picture', () => expect(squaresOf(picture), want));
  }

  test('parseFrame reads the platform message', () {
    final frame = parseFrame({
      'width': 3000.0,
      'height': 4000.0,
      'codes': [
        {
          'text': 'https://box.example/?l=A',
          'corners': [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0],
        },
      ],
      'spots': [
        [9.0, 10.0, 0.5],
      ],
    });
    expect(frame.spots, [(at: const Offset(9, 10), score: 0.5)]);
    expect(frame.size, const Size(3000, 4000));
    expect(frame.codes.single.text, 'https://box.example/?l=A');
    expect(frame.codes.single.corners, const [
      Offset(1, 2),
      Offset(3, 4),
      Offset(5, 6),
      Offset(7, 8),
    ]);
  });

  test('parseFrame accepts a frame with no codes', () {
    expect(
      parseFrame({'width': 1.0, 'height': 1.0, 'codes': <Object?>[]}).codes,
      isEmpty,
    );
  });
}
