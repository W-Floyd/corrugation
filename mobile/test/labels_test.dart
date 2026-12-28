import 'dart:convert';

import 'package:corrugation/inventory.dart';
import 'package:corrugation/label_list.dart';
import 'package:corrugation/label_drawing.dart';
import 'package:corrugation/labels_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  const lists = <(String, List<Label>)>[
    ('', []),
    (
      'A1\r\n\n B2 | Two | x',
      [(code: 'A1', text: null), (code: 'B2', text: 'Two | x')],
    ),
    (
      'C3\tThree\n| none\nD|',
      [(code: 'C3', text: 'Three'), (code: 'D', text: null)],
    ),
  ];
  for (final (list, want) in lists) {
    test('parses ${jsonEncode(list)}', () => expect(parseLabels(list), want));
  }

  const runs = <(String, int, List<String>)>[
    ('CZM9', 3, ['CZM9', 'CZM10', 'CZM11']),
    ('A099', 2, ['A099', 'A100']),
    (' 7 ', 2, ['7', '8']),
    ('A', 2, []),
    ('A1', 0, []),
  ];
  for (final (first, count, want) in runs) {
    test('$count from "$first"', () => expect(runOfCodes(first, count), want));
  }

  const series = <(List<String>, String)>[
    (['CZM1', 'CZM10', 'CZM9', 'X99', 'foo'], 'CZM11'),
    (['A009'], 'A010'),
    ([], ''),
  ];
  for (final (refs, want) in series) {
    test('after $refs', () => expect(nextInSeries(refs), want));
  }

  const prefixes = <(String, List<String>, String?)>[
    ('CZM', ['CZM2', 'CZM17', 'CZM9', 'X99'], 'CZM18'),
    (' czm ', ['CZM17'], 'CZM18'),
    ('A-', ['A-009', 'A3'], 'A-010'),
    // Another series, only part of one, or a number already.
    ('CZ', ['CZM17'], null),
    ('CZM', ['CZMX17', 'ACZM5', 'CZM'], null),
    ('CZM1', ['CZM17'], null),
    ('CZM17', ['CZM17'], null),
    ('', ['17'], null),
  ];
  for (final (prefix, refs, want) in prefixes) {
    test(
      'after "$prefix" in $refs',
      () => expect(nextWithPrefix(prefix, refs), want),
    );
  }

  test('adds what is not there yet', () {
    expect(
      addLabels('A1\n', [(code: 'A1', text: null), (code: 'B', text: 't')]),
      'A1\nB | t',
    );
    expect(addLabels('', [(code: 'A', text: null)]), 'A');
  });

  test('labels for records', () {
    const records = [
      Record(id: 1, ref: ' A1 ', title: 'a\nb'),
      Record(id: 2, title: 'x'),
    ];
    expect(labelsFor(records), [(code: 'A1', text: null)]);
    expect(labelsFor(records, names: true), [(code: 'A1', text: 'a b')]);
  });

  testWidgets('prints a run, sparing the labels marked used', (tester) async {
    tester.view.physicalSize = const Size(700, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final printed = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('net.nfet.printing'),
      (call) async {
        printed.add(call.method);
        return 0;
      },
    );
    final server = FakeServer();
    server.records[1]['ReferenceNumber'] = 'CZM7';
    // By number, though its name comes first.
    server.records.add({
      'ID': 5,
      'ParentID': 1,
      'Title': 'Bits',
      'ReferenceNumber': 'CZM10',
    });
    await openHome(tester, server, link: {'r': '1'});
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Print labels'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, 'CZM11'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'How many'), '2');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.tap(find.text('Print their names'));
    await tester.pump();
    await tester.tap(find.text('Add 2 in Garage'));
    await tester.pump();
    expect(find.text('Labels (4)'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'CZM13'), findsOneWidget);

    final number = find.descendant(
      of: find.byType(SheetPicker),
      matching: find.text('1'),
    );
    expect(find.byType(LabelPaper), isNot(paints..path()));
    expect(number, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(
      find.byType(LabelPaper),
      paints
        ..path()
        ..paragraph(),
    );
    expect(find.text('CZM1: may not scan'), findsOneWidget);
    expect(number, findsNothing);

    // Down the first column, from the first label to the third.
    final picker = tester.getRect(find.byType(LabelPaper));
    final from = picker.topLeft + const Offset(100, 72) * picker.width / 612;
    final drag = await tester.startGesture(from);
    await drag.moveBy(Offset(0, picker.height / 11));
    await drag.moveBy(Offset(0, picker.height / 11));
    await drag.up();
    await tester.pump();
    expect(number, findsOneWidget);
    server.writes.clear();

    await tester.tap(find.text('Print'));
    await tester.pump();
    await tester.pump();
    final sent = server.writes.single;
    expect(sent, startsWith('POST /api/labels '));
    expect(jsonDecode(sent.substring('POST /api/labels '.length)), {
      'site': 'https://box.example',
      'labels': [
        {'code': 'CZM11'},
        {'code': 'CZM12'},
        {'code': 'CZM7', 'text': 'Tool box'},
        {'code': 'CZM10', 'text': 'Bits'},
      ],
      'repeat': 1,
      'skip': '1,2,3',
      'outline': false,
    });
    expect(find.text('CZM1: may not scan'), findsOneWidget);
    expect(printed, contains('printPdf'));
  });

  for (final (what, change, sheets, marks, error)
      in <(String, void Function(FakeServer), int, bool, String?)>[
        ('pages through sheets', (_) {}, 2, true, null),
        (
          'does without a preview from an older server',
          (server) => server.labelDrawings = false,
          1,
          false,
          null,
        ),
        (
          'says why there is no preview',
          (server) => server.failing.add('POST /api/labels/drawing'),
          1,
          false,
          'Couldn’t preview the labels: Broken',
        ),
      ]) {
    testWidgets(what, (tester) async {
      tester.view.physicalSize = const Size(700, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = FakeServer();
      change(server);
      await openHome(tester, server);
      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Print labels'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'How many'), '31');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      expect(server.writes, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      final paper = find.byType(LabelPaper);
      expect(paper, marks ? (paints..path()) : isNot(paints..path()));
      expect(find.textContaining('Couldn’t'), switch (error) {
        null => findsNothing,
        _ => findsOneWidget,
      });
      if (error != null) expect(find.text(error), findsOneWidget);
      expect(
        find.text('Sheet 1 of 2'),
        sheets > 1 ? findsOneWidget : findsNothing,
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Print'))
            .enabled,
        isTrue,
      );
      if (sheets == 1) return;

      await tester.tap(find.byTooltip('Next sheet'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Sheet 2 of 2'), findsOneWidget);
      // Only the first is ever part used.
      await tester.tap(find.byType(SheetPicker));
      await tester.pump();
      expect(find.text('Clear'), findsNothing);
      await tester.tap(find.byTooltip('Enlarge'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byType(LabelPaper), paints..path());
    });
  }

  for (final width in [320.0, 1200.0]) {
    testWidgets('fits $width wide with large text', (tester) async {
      tester.view.physicalSize = Size(width, 3000);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await openHome(tester, FakeServer());
      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Print labels'));
      await tester.pumpAndSettle();
      expect(find.byType(SheetPicker), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
