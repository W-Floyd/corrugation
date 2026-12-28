import 'dart:io';
import 'dart:typed_data';

import 'package:corrugation/api.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/new_photo.dart';
import 'package:corrugation/upload_files.dart';
import 'package:corrugation/upload_files_io.dart';
import 'package:corrugation/uploads.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_server.dart';

class MemoryFiles implements UploadFiles {
  final all = <String, Uint8List>{};
  bool full = false;

  @override
  Future<List<String>> names() async => [...all.keys];
  @override
  Future<Uint8List> read(String name) async => all[name]!;
  @override
  Future<void> write(String name, Uint8List bytes) async =>
      full ? throw StateError('Full') : all[name] = bytes;
  @override
  Future<void> delete(String name) async => all.remove(name);

  /// Without the parts of the names that are the time.
  List<String> get kinds =>
      [for (final n in all.keys) n.replaceFirst(RegExp(r'^\d+'), '')]..sort();
}

void main() {
  late FakeServer server;
  late Uploads uploads;
  var signedOut = false;

  /// As if the app had just been opened.
  Uploads open([UploadFiles? files]) => Uploads(
    Api(
      Uri.parse('https://box.example'),
      client: MockClient(
        (r) async =>
            signedOut ? http.Response('', 401) : await server.answer(r),
      ),
    ),
    files: files,
  );

  setUp(() {
    server = FakeServer();
    signedOut = false;
    uploads = open();
  });

  NewPhoto photo([int byte = 1]) =>
      NewPhoto(Uint8List.fromList([byte]), 'a.jpg', type: 'image/jpeg');
  Object? photosOf(int id) => [
    for (final a
        in server.records.singleWhere((r) => r['ID'] == id)['Artifacts']
            as List)
      (a as Map)['ID'],
  ];

  test('a photo added once the item is there joins it', () async {
    final item = uploads.add(const RecordFields(title: 'Drill'), [photo()]);
    var once = false;
    uploads.refresh = () async {
      if (once) return;
      once = true;
      expect(uploads.addTo(item, [photo()]), isTrue);
    };
    expect(await item.done, 50);
    expect(photosOf(50), [100, 101]);
    expect(uploads.isEmpty, isTrue);
    expect(uploads.addTo(item, [photo()]), isFalse);
  });

  test('photos join what is there by then', () async {
    const kitchen = Record(id: 4, title: 'Kitchen');
    final first = uploads.addPhotos(kitchen, [photo()])!;
    expect(uploads.addPhotos(kitchen, [photo()]), isNull);
    // By someone else.
    server.records[3]['Artifacts'] = [
      {'ID': 7},
    ];
    await first.done;
    expect(photosOf(4), [7, 100, 101]);
  });

  test('one that fails holds nothing up', () async {
    final gone = uploads.addPhotos(const Record(id: 4), [photo()])!;
    server.failing.add('PATCH /api/record/4');
    final item = uploads.add(const RecordFields(title: 'Drill'), []);
    await item.done;
    expect(gone.error, 'Broken');
    server.failing.clear();
    uploads.retry();
    expect(await gone.done, 4);
    expect(photosOf(4), [100]);
  });

  test('what signing in again interrupts goes on', () async {
    signedOut = true;
    final item = uploads.add(const RecordFields(title: 'Drill'), [photo()]);
    await pumpEventQueue();
    expect(uploads.all, [item]);
    expect(item.error, isNull);
    signedOut = false;
    uploads.start();
    expect(await item.done, 50);
  });

  test('one held waits for its number and photos', () async {
    final item = uploads.add(const RecordFields(parentId: 1), [
      photo(),
    ], held: true);
    uploads.addTo(item, [photo()]);
    uploads.dropPhoto(item);
    uploads.number(item, 'CZM18');
    await pumpEventQueue();
    expect(server.writes, isEmpty);
    expect(item.name, 'CZM18');
    expect(uploads.refs(), ['CZM18']);
    uploads.release(item);
    expect(await item.done, 50);
    expect(server.records.last['ReferenceNumber'], 'CZM18');
    expect(server.records.last['ParentID'], 1);
    expect(photosOf(50), [100]);

    final only = uploads.add(const RecordFields(), [photo()], held: true);
    uploads.dropPhoto(only);
    expect(uploads.isEmpty, isTrue);
  });

  group('once the app is opened again', () {
    late MemoryFiles files;
    setUp(() => files = MemoryFiles());

    const drill = RecordFields(
      title: 'Drill',
      ref: 'CZM18',
      description: 'Red',
      quantity: 2,
      parentId: 1,
      unsuggested: true,
    );

    /// Closes the app where the next request to [path] would be answered.
    Future<void> closeAt(Uploads old, String path) async {
      server.failing.add(path);
      old.start();
      await pumpEventQueue();
      old.dispose();
      server.failing.clear();
      server.writes.clear();
    }

    for (final (at, sent) in [
      (
        'POST /api/artifact',
        [
          'POST /api/artifact <photo>',
          'POST /api/artifact <photo>',
          'POST /api/record',
        ],
      ),
      // Its photos are there, so aren't sent twice.
      ('POST /api/record', ['POST /api/record']),
    ]) {
      test('goes on from $at', () async {
        final old = open(files)..add(drill, [photo(1), photo(2)]);
        await closeAt(old, at);
        final again = open(files);
        await again.start();
        expect([
          for (final w in server.writes)
            w.startsWith('POST /api/record') ? 'POST /api/record' : w,
        ], sent);
        final made = {...server.records.last}..remove('ID');
        expect(made, {
          'Title': 'Drill',
          'ReferenceNumber': 'CZM18',
          'Description': 'Red',
          'Quantity': 2,
          'ParentID': 1,
          'ExcludeFromSuggestionSearch': true,
          'Artifacts': [
            {'ID': 100},
            {'ID': 101},
          ],
        });
        await pumpEventQueue();
        expect(files.all, isEmpty);
      });
    }

    test('adds a missing photo without making the item twice', () async {
      final old = open(files);
      final item = old.add(drill, [photo()]);
      old.refresh = () async {
        old.addTo(item, [photo()]);
        server.failing.add('POST /api/artifact');
      };
      await pumpEventQueue();
      expect(files.kinds, ['-0', '-1', '.json']);
      old.dispose();
      server.failing.clear();
      await open(files).start();
      expect(server.records, hasLength(5));
      expect(photosOf(50), [100, 101]);
    });

    test('sends what was held, in the order it was added', () async {
      final old = open(files)
        ..add(const RecordFields(title: 'A'), [photo(7)], held: true)
        ..add(const RecordFields(title: 'B'), [], held: true)
        ..addPhotos(const Record(id: 4), [photo()]);
      old.dispose();
      await pumpEventQueue();
      final again = open(files);
      again.add(const RecordFields(title: 'C'), []);
      await pumpEventQueue();
      expect(
        [for (final r in server.records.skip(4)) r['Title']],
        ['A', 'B', 'C'],
      );
      expect(photosOf(4), hasLength(1));
    });

    test('nothing is left of what was discarded', () async {
      final now = open(files);
      final one = now.add(drill, [photo()], held: true);
      now.add(drill, [photo()], held: true);
      now.discard(one);
      await pumpEventQueue();
      expect(files.kinds, ['-0', '.json']);
      now.clear();
      await pumpEventQueue();
      expect(files.all, isEmpty);
    });

    test('a photo taken again replaces the one dropped', () async {
      final now = open(files);
      final item = now.add(drill, [photo(1), photo(2)], held: true);
      await pumpEventQueue();
      now.dropPhoto(item);
      now.addTo(item, [photo(3)]);
      await pumpEventQueue();
      final again = open(files);
      signedOut = true;
      await again.start();
      expect([for (final p in again.all.single.photos) p.bytes.single], [1, 3]);
    });

    test('what can’t be read holds nothing up', () async {
      open(files)
        ..add(drill, [photo()], held: true)
        ..add(drill, [photo()], held: true);
      await pumpEventQueue();
      final [
        first,
        ...,
      ] = files.all.keys.where((n) => n.endsWith('-0')).toList()
        ..sort();
      files.all
        ..remove(first)
        ..['1.json'] = Uint8List.fromList([1])
        ..['2-0'] = Uint8List(1);
      await open(files).start();
      await pumpEventQueue();
      expect(server.records, hasLength(5));
      // Nothing says what the lone photo was for.
      expect(files.all.keys, contains('1.json'));
      expect(files.all.keys, isNot(contains('2-0')));
    });

    test('without room to keep them, they are still sent', () async {
      files.full = true;
      final item = open(files).add(drill, [photo()]);
      expect(await item.done, 50);
    });
  });

  test('a folder gives back what was written to it', () async {
    final top = Directory.systemTemp.createTempSync();
    addTearDown(() => top.deleteSync(recursive: true));
    final folder = UploadFolder(() async => Directory('${top.path}/a/b'));
    expect(await folder.names(), isEmpty);
    await folder.write('1-0', Uint8List.fromList([1]));
    await folder.write('1-0', Uint8List.fromList([2]));
    // Cut short.
    File('${top.path}/a/b/.part').writeAsBytesSync([9]);
    expect(await folder.names(), ['1-0']);
    expect(await folder.read('1-0'), [2]);
    await folder.delete('1-0');
    await folder.delete('1-0');
    expect(await folder.names(), isEmpty);
  });
}
