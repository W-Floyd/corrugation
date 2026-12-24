import 'dart:ui';

import 'package:corrugation/label_camera.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
