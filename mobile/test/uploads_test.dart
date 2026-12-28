import 'dart:typed_data';

import 'package:corrugation/api.dart';
import 'package:corrugation/inventory.dart';
import 'package:corrugation/new_photo.dart';
import 'package:corrugation/uploads.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late Uploads uploads;
  var signedOut = false;

  setUp(() {
    server = FakeServer();
    signedOut = false;
    uploads = Uploads(
      Api(
        Uri.parse('https://box.example'),
        client: MockClient(
          (r) async =>
              signedOut ? http.Response('', 401) : await server.answer(r),
        ),
      ),
    );
  });

  NewPhoto photo() => NewPhoto(Uint8List.fromList([1]), 'a.jpg');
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
}
