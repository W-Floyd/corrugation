import 'package:corrugation/inventory.dart';
import 'package:corrugation/label_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final inventory = Inventory(const [
    Record(id: 1, title: 'Garage'),
    Record(id: 2, parentId: 1, title: 'Tool box', ref: ' CZM2 '),
    Record(id: 3, parentId: 2, title: 'Pouch'),
    Record(id: 4, parentId: 3, title: 'Soldering iron', description: 'Red'),
    Record(id: 5, title: 'Iron', ref: '5'),
    // A cycle and a parent that is gone.
    Record(id: 6, parentId: 7, title: 'Loop A'),
    Record(id: 7, parentId: 6, title: 'Loop B'),
    Record(id: 8, parentId: 99, title: 'Orphan', description: 'solder iron'),
  ]);

  test('resolve', () {
    expect(inventory.resolve(const LabelLink.ref('czm2'))?.id, 2);
    expect(inventory.resolve(const LabelLink.id(4))?.id, 4);
    expect(inventory.resolve(const LabelLink.ref('4')), isNull);
    expect(inventory.resolve(const LabelLink.id(99)), isNull);
  });

  final holderCases = <(List<int>, Map<int, List<int>>)>[
    (
      [4],
      {
        4: [4],
        3: [4],
        2: [4],
        1: [4],
      },
    ),
    (
      [4, 3],
      {
        4: [4],
        3: [4, 3],
        2: [4, 3],
        1: [4, 3],
      },
    ),
    (
      [5, 5],
      {
        5: [5],
      },
    ),
    (
      [6],
      {
        6: [6],
        7: [6],
      },
    ),
    (
      [8],
      {
        8: [8],
      },
    ),
    ([99], {}),
    ([], {}),
  ];
  for (final (targets, want) in holderCases) {
    test('holdersOf $targets', () {
      final got = inventory
          .holdersOf(targets)
          .map((id, rs) => MapEntry(id, [for (final r in rs) r.id]));
      expect(got, want);
    });
  }

  const linkCases = <(int, Map<String, String>)>[
    (2, {'r': '2'}),
    (4, {'r': '3', 'i': '4'}),
    (5, {'i': '5'}),
  ];
  for (final (id, want) in linkCases) {
    test('linkTo $id', () => expect(inventory.linkTo(inventory[id]!), want));
  }

  const insideCases = <(int, List<int>)>[
    (0, [1, 2, 3, 4, 5]),
    (2, [3, 4]),
    (4, []),
    (6, [7]),
  ];
  for (final (id, want) in insideCases) {
    test('insideOf $id', () {
      expect([for (final r in inventory.insideOf(id)) r.id], want);
    });
  }

  test('childrenOf sorts by title, reference, then ID', () {
    final sorted = Inventory(const [
      Record(id: 1),
      Record(id: 2, ref: 'CYM10'),
      Record(id: 3, ref: 'cym9'),
      Record(id: 4, title: 'box 10'),
      Record(id: 5, title: 'Box 9', ref: 'z'),
      Record(id: 6, title: 'box 9', ref: 'a'),
      Record(id: 7, title: ' '),
    ]).childrenOf(0);
    expect([for (final r in sorted) r.id], [6, 5, 4, 3, 2, 1, 7]);
  });

  const searchCases = <(String, List<int>)>[
    ('iron', [4, 5, 8]),
    ('IRON sold', [4, 8]),
    ('red', [4]),
    ('czm2', [2]),
    ('absent', []),
    ('  ', []),
  ];
  for (final (query, want) in searchCases) {
    test('search "$query"', () {
      expect([for (final r in inventory.search(query)) r.id], want);
    });
  }

  const homeCases = <(int, String, List<int>)>[
    // Containers first; never itself or what is inside it.
    (2, '', [1, 6, 7, 5, 8]),
    (4, 'iron', [5, 8]),
    (8, '5', [5]),
    (5, 'CZM2', [2]),
    (5, '3', [3]),
    (1, 'pouch', []),
    (6, 'loop', []),
  ];
  for (final (id, query, want) in homeCases) {
    test('homes for $id matching "$query"', () {
      final homes = inventory.homesFor(inventory[id]!, query);
      expect([for (final r in homes) r.id], want);
    });
  }

  const refCases = <(String, int?, bool)>[
    ('5', null, true),
    (' 5 ', null, true),
    ('5', 5, false),
    ('5', 4, true),
    ('6', null, false),
    ('', null, false),
  ];
  for (final (ref, except, want) in refCases) {
    test('ref "$ref" taken, except by $except', () {
      expect(inventory.refTaken(ref, except: except), want);
    });
  }

  test('saving keeps what changed elsewhere, unless changed here too', () {
    const before = RecordFields(title: 'a', ref: 'r', quantity: 1, parentId: 1);
    const elsewhere = RecordFields(
      title: 'b',
      description: 'd',
      quantity: 2,
      parentId: 3,
    );
    const form = RecordFields(title: 'c', ref: 'r', parentId: 1);
    expect(
      form.onto(elsewhere, since: before),
      const RecordFields(title: 'c', description: 'd', parentId: 3),
    );
  });
}
