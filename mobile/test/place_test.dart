import 'package:corrugation/inventory.dart';
import 'package:corrugation/place.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final inventory = Inventory(const [
    Record(id: 1, title: 'Garage', ref: 'CZM1'),
    Record(id: 2, parentId: 1, title: 'Lights'),
    Record(id: 3, title: 'Loose'),
    Record(id: 4, parentId: 99, title: 'Orphan'),
  ]);

  // Query, container, selected, missing.
  const cases = <(Query, int, int?, String?)>[
    ({}, 0, null, null),
    ({'r': '1'}, 1, null, null),
    ({'record': '1'}, 1, null, null),
    ({'r': '0'}, 0, null, null),
    ({'r': '99'}, 0, null, '#99'),
    ({'r': 'x'}, 0, null, '#x'),
    ({'l': ' czm1 '}, 1, null, null),
    ({'l': 'CZM9'}, 0, null, 'CZM9'),
    ({'r': '1', 'l': 'CZM9'}, 1, null, null),
    ({'i': '2'}, 1, 2, null),
    ({'r': '3', 'i': '2'}, 1, 2, null),
    ({'i': '3'}, 0, 3, null),
    ({'i': '4'}, 0, 4, null),
    ({'r': '1', 'i': '99'}, 1, null, '#99'),
    ({'i': '99'}, 0, null, '#99'),
    ({'q': 'lights'}, 0, null, null),
  ];
  for (final (query, container, selected, missing) in cases) {
    test('$query', () {
      final place = resolvePlace(query, inventory);
      expect(
        (place.id, place.selected?.id, place.missing),
        (container, selected, missing),
      );
    });
  }
}
