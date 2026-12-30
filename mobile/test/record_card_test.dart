import 'package:corrugation/api.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/record_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
  return x > y ? x / y : y / x;
}

void main() {
  for (final brightness in Brightness.values) {
    test('$brightness tiles are distinct and legible', () {
      for (var id = 1; id <= 2000; id++) {
        final (:back, :front) = tileColors(id, brightness);
        expect(contrast(back, front), greaterThan(3), reason: '$id');
        // Of its neighbours in a row of three or so.
        for (final near in [id + 1, id + 2, id + 3]) {
          final hues = [
            HSLColor.fromColor(back).hue,
            HSLColor.fromColor(tileColors(near, brightness).back).hue,
          ];
          final apart = (hues[0] - hues[1]).abs();
          expect(
            apart > 180 ? 360 - apart : apart,
            greaterThan(45),
            reason: '$id and $near',
          );
        }
      }
    });
  }

  for (final (photos, coloured) in [
    (<int>[], true),
    ([9], false),
  ]) {
    testWidgets('with photos $photos, coloured: $coloured', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 200,
            height: 260,
            child: RecordCard(
              record: Record(id: 5, title: 'Lamp', photos: photos),
              api: Api(Uri.parse('http://test')),
              inside: 0,
              onTap: () {},
              onDetails: () {},
            ),
          ),
        ),
      );
      final back = tileColors(5, Brightness.light).back;
      expect(
        find.byWidgetPredicate((w) => w is ColoredBox && w.color == back),
        coloured ? findsOneWidget : findsNothing,
      );
    });
  }
}
