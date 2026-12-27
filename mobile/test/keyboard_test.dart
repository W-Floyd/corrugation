import 'package:corrugation/app_router.dart';
import 'package:corrugation/record_card.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

const _keys = {
  'enter': LogicalKeyboardKey.enter,
  'esc': LogicalKeyboardKey.escape,
  'back': LogicalKeyboardKey.backspace,
  'left': LogicalKeyboardKey.arrowLeft,
  'right': LogicalKeyboardKey.arrowRight,
  'up': LogicalKeyboardKey.arrowUp,
  'down': LogicalKeyboardKey.arrowDown,
  'tab': LogicalKeyboardKey.tab,
  'del': LogicalKeyboardKey.delete,
  '/': LogicalKeyboardKey.slash,
  '?': LogicalKeyboardKey.slash,
};

void main() {
  late FakeServer server;
  late AppRouter router;

  Future<void> open(
    WidgetTester tester, {
    Map<String, String> link = const {},
    double width = 1200,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    router = (await openHome(tester, server, link: link)).router;
  }

  setUp(() => server = FakeServer());

  /// Presses keys such as "down" and "⇧N", one after another.
  Future<void> press(WidgetTester tester, String keys) async {
    for (final name in keys.split(' ')) {
      final shift = name.startsWith('⇧');
      final letter = shift ? name.substring(1) : name;
      final key =
          _keys[letter] ??
          LogicalKeyboardKey(letter.toLowerCase().codeUnitAt(0));
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(
        key,
        character: letter.length == 1 ? letter : null,
      );
      await tester.sendKeyUpEvent(key);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }
  }

  String? highlighted(WidgetTester tester) => tester
      .widgetList<RecordCard>(find.byType(RecordCard))
      .where((c) => c.selected)
      .firstOrNull
      ?.record
      .name;

  // Keys, then where that leads and what is highlighted there.
  const moves = <(String, String, Map<String, String>, String?)>[
    ('nothing until a key', '', {}, null),
    ('the first', 'down', {}, 'Garage'),
    ('along', 'right right', {}, 'Kitchen'),
    ('not past the end', 'right right right right', {}, 'Kitchen'),
    ('not past the start', 'right left left up', {}, 'Garage'),
    ('nothing after Esc', 'right esc', {}, null),
    ('Esc again stays', 'right esc esc', {}, null),
    ('in, onto the first', 'right enter', {'r': '1'}, 'Tool box'),
    ('in twice', 'right enter enter', {'r': '2'}, 'Iron'),
    (
      'back up, onto where it was',
      'right enter enter back',
      {'r': '1'},
      'Tool box',
    ),
    ('up to the top', 'right enter back back', {}, 'Garage'),
  ];
  for (final (name, keys, place, want) in moves) {
    testWidgets('highlights $name', (tester) async {
      await open(tester);
      if (keys.isNotEmpty) await press(tester, keys);
      expect(router.query, place);
      expect(highlighted(tester), want);
    });
  }

  testWidgets('goes by rows, even to a shorter one, keeping in view', (
    tester,
  ) async {
    server.records = [
      for (var i = 1; i <= 41; i++) {'ID': i, 'Title': 'Item $i'},
    ];
    await open(tester);
    await press(tester, 'down down');
    // Three across.
    expect(highlighted(tester), 'Item 4');
    await press(tester, 'right right up');
    expect(highlighted(tester), 'Item 3');
    for (var i = 0; i < 13; i++) {
      await press(tester, 'down');
      expect(find.text(highlighted(tester)!).hitTestable(), findsWidgets);
    }
    expect(highlighted(tester), 'Item 41');
    await press(tester, 'down');
    expect(highlighted(tester), 'Item 41');
  });

  // Keys that open a page, after highlighting Garage, and a text that tells which.
  const pages = <(String, String)>[
    ('E', 'Edit Garage'),
    ('M', 'Move Garage'),
    ('N', 'New item'),
    ('⇧N', 'In Garage'),
    ('D', 'Delete Garage?'),
    ('del', 'Delete Garage?'),
    ('?', 'Do something, or go to an item'),
  ];
  for (final (key, want) in pages) {
    testWidgets('$key opens, and Esc closes', (tester) async {
      await open(tester);
      await press(tester, 'down $key');
      expect(find.text(want), findsOneWidget);
      await press(tester, 'esc');
      expect(find.text(want), findsNothing);
      expect(highlighted(tester), 'Garage');
      // The page has the keys again.
      await press(tester, 'right');
      expect(highlighted(tester), 'Kitchen');
      expect(server.writes, isEmpty);
    });
  }

  testWidgets('keys do nothing with other modifiers or nothing highlighted', (
    tester,
  ) async {
    await open(tester);
    await press(tester, 'D ⇧N enter');
    await press(tester, 'down');
    for (final modifier in [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.altLeft,
    ]) {
      await tester.sendKeyDownEvent(modifier);
      await press(tester, 'D');
      await press(tester, 'N');
      await tester.sendKeyUpEvent(modifier);
    }
    expect(find.byType(RecordCard), findsNWidgets(2));
    expect(find.byType(Dialog), findsNothing);
    expect(router.query, isEmpty);
  });

  testWidgets('highlights the next after a deletion', (tester) async {
    server.records = [
      for (final (i, name) in ['A', 'B', 'C'].indexed)
        {'ID': i + 1, 'Title': name},
    ];
    await open(tester);
    await press(tester, 'right right D');
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(server.writes, ['DELETE /api/record/2']);
    expect(highlighted(tester), 'C');
  });

  testWidgets('searches from the keyboard', (tester) async {
    await open(tester);
    await press(tester, '/');
    // Typing is only typing.
    await tester.enterText(find.byType(TextField), 'iron');
    await press(tester, 'E D N G');
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(AppBar), findsNothing);
    await press(tester, 'down');
    expect(router.query, {'q': 'iron'});
    expect(highlighted(tester), 'Iron');
    await press(tester, 'W');
    expect(server.searches.last.keys, isNot(contains('searchTextEmbedded')));
    await press(tester, 'esc');
    expect(highlighted(tester), isNull);
    await press(tester, 'esc');
    expect(router.query, isEmpty);
  });

  testWidgets('Enter presses the button that has the focus', (tester) async {
    await open(tester);
    await press(tester, 'down');
    Focus.of(tester.element(find.byIcon(Icons.add).first)).requestFocus();
    await tester.pump();
    await press(tester, 'enter');
    expect(find.text('New item'), findsOneWidget);
    expect(router.query, isEmpty);
  });

  testWidgets('the palette does things and goes places', (tester) async {
    await open(tester);
    await press(tester, 'down ?');
    // Nothing is chosen yet.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    // Not available here.
    expect(find.text('Go up a level'), findsNothing);
    await tester.enterText(find.byType(TextField).last, 'garage ed');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Edit Garage'), findsOneWidget);
    await press(tester, 'esc ?');
    await tester.enterText(find.byType(TextField).last, 'iro');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(router.query, {'r': '2', 'i': '3'});
    expect(highlighted(tester), 'Iron');
  });

  testWidgets('moves with the arrows', (tester) async {
    await open(tester);
    await press(tester, 'right M');
    // World is where it is, so is passed over.
    await press(tester, 'down');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(server.writes, ['PATCH /api/record/1 {"ParentID":4}']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('shows details beside the list', (tester) async {
    await open(tester);
    expect(find.textContaining('Choose an item'), findsOneWidget);
    await press(tester, 'down enter');
    // Of the highlighted one, and once that is cleared, of where this is.
    expect(find.text('In Garage'), findsOneWidget);
    expect(find.text('Contains'), findsOneWidget);
    await press(tester, 'esc');
    expect(find.text('In World'), findsOneWidget);
    expect(find.text('Contains'), findsNothing);
    await tester.tap(find.text('Tool box'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(RecordCard, 'Iron'));
    await tester.pumpAndSettle();
    expect(find.text('Red one'), findsNWidgets(2));
    // It is in view.
    expect(find.text('Show in place'), findsNothing);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Iron'), findsOneWidget);
    await press(tester, 'esc');
    await tester.tap(find.widgetWithText(FilledButton, 'Open'));
    await tester.pumpAndSettle();
    expect(find.text('Empty'), findsOneWidget);
    // Inside it now.
    expect(find.widgetWithText(FilledButton, 'Open'), findsNothing);
  });

  testWidgets('Enter shows details over a narrow list', (tester) async {
    await open(tester, width: 700, link: {'r': '2'});
    await press(tester, 'down enter');
    expect(find.text('Show in place'), findsOneWidget);
  });

  // The key, the field it is pressed in, and whether it saves.
  for (final (keys, label, saves) in [
    ('enter', 'Name', true),
    ('enter', 'Description', false),
    ('ctrl enter', 'Description', true),
    ('ctrl S', 'Name', true),
  ]) {
    testWidgets('$keys in $label ${saves ? 'saves' : 'does not save'}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await open(tester, link: {'r': '4'});
        await press(tester, 'E');
        await tester.enterText(find.widgetWithText(TextField, label), 'x');
        await tester.pump();
        final control = keys.startsWith('ctrl');
        if (control) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        }
        await press(tester, keys.split(' ').last);
        if (control) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        expect(server.writes, hasLength(saves ? 1 : 0));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // What is typed as a reference number, what Tab makes of it, and whether it stays there.
  for (final (typed, want, stays) in [
    ('CZM', 'CZM2', true),
    ('czm', 'CZM2', true),
    ('X', 'X', false),
    ('CZM7', 'CZM7', false),
    ('', '', false),
  ]) {
    testWidgets('Tab after "$typed" gives "$want"', (tester) async {
      await open(tester, link: {'r': '4'});
      await press(tester, 'E');
      final field = find.widgetWithText(TextField, 'Reference number');
      await tester.tap(field);
      await tester.enterText(field, typed);
      await tester.pump();
      final text = tester.widget<TextField>(field);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(text.controller!.text, want);
      expect(text.focusNode!.hasPrimaryFocus, stays);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(text.controller!.text, want);
      expect(text.focusNode!.hasPrimaryFocus, isFalse);
    });
  }
}
