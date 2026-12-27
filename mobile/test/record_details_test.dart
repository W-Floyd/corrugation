import 'package:corrugation/api.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/record_details.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A blank child (id 5, no title/ref) shown under "Contains". Its reference
  // number stands in only when nothing better is offered.
  final parent = const Record(id: 1, title: 'Tool box');
  final blankChild = const Record(id: 5, parentId: 1, photos: [99]);
  final namedChild = const Record(id: 6, parentId: 1, title: 'Hammer');
  final inventory = Inventory([parent, blankChild, namedChild]);

  Widget details({String Function(Record)? nameOf}) => MaterialApp(
    home: Scaffold(
      body: RecordDetails(
        record: parent,
        inventory: inventory,
        api: Api(Uri.parse('http://test')),
        suggestion: null,
        nameOf: nameOf,
        onAction: (_) {},
        onOpen: (_) {},
        strip: false,
      ),
    ),
  );

  final cases =
      <
        ({
          String name,
          String Function(Record)? nameOf,
          String shows,
          String hides,
        })
      >[
        (
          name: 'falls back to the reference number with no resolver',
          nameOf: null,
          shows: '#5',
          hides: 'Cordless drill',
        ),
        (
          name: 'uses the suggested title for a blank child',
          nameOf: (r) => r.id == 5 ? 'Cordless drill' : r.name,
          shows: 'Cordless drill',
          hides: '#5',
        ),
      ];

  for (final c in cases) {
    testWidgets('Contains ${c.name}', (tester) async {
      await tester.pumpWidget(details(nameOf: c.nameOf));
      expect(find.text('Contains'), findsOneWidget);
      expect(find.text(c.shows), findsOneWidget);
      expect(find.text(c.hides), findsNothing);
      // A child with its own title is never overridden.
      expect(find.text('Hammer'), findsOneWidget);
    });
  }
}
