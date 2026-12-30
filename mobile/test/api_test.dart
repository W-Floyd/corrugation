import 'dart:convert';
import 'dart:typed_data';

import 'package:corrugation/api.dart';
import 'package:corrugation/inventory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Api api(
    int status,
    String body, {
    String? token,
    void Function(http.Request)? onRequest,
  }) => Api(
    Uri.parse('https://box.example'),
    token: () => token,
    client: MockClient((r) async {
      onRequest?.call(r);
      return http.Response.bytes(utf8.encode(body), status);
    }),
  );

  for (final status in [200, 207]) {
    test('$status parses records', () async {
      late http.Request sent;
      final (:records, :partial) = await api(
        status,
        '[{"ID":2,"ParentID":1,"Title":"Café","Quantity":3},{"ID":1}]',
        token: 'tok',
        onRequest: (r) => sent = r,
      ).search('a&b c');
      expect(partial, status == 207);
      expect(records.first.name, 'Café');
      expect(records.first.parentId, 1);
      expect(records.last.name, '#1');
      expect(sent.url.queryParameters['search'], 'a&b c');
      expect(sent.headers['Authorization'], 'Bearer tok');
    });
  }

  test('no token, no header; null body is empty', () async {
    late http.Request sent;
    expect(
      await api(200, 'null', onRequest: (r) => sent = r).allRecords(),
      isEmpty,
    );
    expect(sent.headers.containsKey('Authorization'), isFalse);
  });

  const scopes = <(int?, SearchKinds, Map<String, String>)>[
    (
      null,
      SearchKinds(),
      {
        'search': 'x',
        'global': 'true',
        'searchImage': 'true',
        'searchTextEmbedded': 'true',
        'searchTextSubstring': 'true',
        'searchSuggested': 'true',
      },
    ),
    (
      5,
      SearchKinds(meaning: false, photos: false, suggestions: false),
      {
        'search': 'x',
        'id': '5',
        'childrenDepth': '-1',
        'searchTextSubstring': 'true',
      },
    ),
  ];
  for (final (within, kinds, want) in scopes) {
    test('search within $within', () async {
      late http.Request sent;
      await api(
        200,
        '[]',
        onRequest: (r) => sent = r,
      ).search('x', within: within, kinds: kinds);
      expect(sent.url.queryParameters, want);
    });
  }

  test('indexing adds up records and photos', () async {
    final got = await api(
      200,
      '{"record":{"complete":[1,2],"pending":[3]},'
      '"artifact":{"complete":[9],"pending":null}}',
    ).indexing();
    expect(got, (done: 3, total: 4));
  });

  const problems = <(int, String, String)>[
    (400, '{"title":"Bad Request","detail":"no"}', 'Bad Request: no'),
    (502, '<html>', 'HTTP 502'),
    (500, '[]', 'HTTP 500'),
  ];
  for (final (status, body, want) in problems) {
    test('$status says "$want"', () {
      expect(
        api(status, body).allRecords(),
        throwsA(isA<ApiException>().having((e) => '$e', 'message', want)),
      );
    });
  }

  final writes =
      <(String, Future<void> Function(Api), String, String, Object?)>[
        (
          'creates, with blanks as null',
          (api) => api.create(
            const RecordFields(title: ' Café ', quantity: 0, parentId: 4),
            photos: [7],
          ),
          'POST /api/record',
          'application/json',
          {
            'Title': 'Café',
            'ReferenceNumber': null,
            'Description': null,
            'Quantity': 0,
            'ParentID': 4,
            'ExcludeFromSuggestionSearch': false,
            'Artifacts': [7],
          },
        ),
        (
          'updates at the top level',
          (api) => api.update(3, const RecordFields(ref: 'A1', parentId: 0)),
          'PUT /api/record/3',
          'application/json',
          {
            'Title': null,
            'ReferenceNumber': 'A1',
            'Description': null,
            'Quantity': null,
            'ExcludeFromSuggestionSearch': false,
          },
        ),
        (
          'moves to the top level',
          (api) => api.move(3, 0),
          'PATCH /api/record/3',
          'application/merge-patch+json',
          {'ParentID': 0},
        ),
        (
          'sets photos',
          (api) => api.setPhotos(3, [1, 2]),
          'PATCH /api/record/3',
          'application/merge-patch+json',
          {
            'Artifacts': [1, 2],
          },
        ),
        ('deletes', (api) => api.delete(3), 'DELETE /api/record/3', '', null),
      ];
  for (final (name, write, target, type, body) in writes) {
    test(name, () async {
      late http.Request sent;
      await write(
        api(200, '{"ID":9}', token: 'tok', onRequest: (r) => sent = r),
      );
      expect('${sent.method} ${sent.url.path}', target);
      expect(sent.headers['Authorization'], 'Bearer tok');
      expect((sent.headers['Content-Type'] ?? '').split(';').first, type);
      expect(sent.body.isEmpty ? null : jsonDecode(sent.body), body);
    });
  }

  const uploads = <(String, String?, String)>[
    ('a.JPG', null, 'image/jpeg'),
    ('a.png', null, 'image/png'),
    ('a', null, 'image/jpeg'),
    ('a.bin', 'image/heic', 'image/heic'),
  ];
  for (final (name, type, want) in uploads) {
    test('uploads $name ($type) as $want', () async {
      late http.Request sent;
      final id = await api(
        200,
        '12',
        token: 'tok',
        onRequest: (r) => sent = r,
      ).uploadPhoto(Uint8List.fromList([65, 66]), name, type: type);
      expect(id, 12);
      expect('${sent.method} ${sent.url.path}', 'POST /api/artifact');
      expect(sent.headers['Authorization'], 'Bearer tok');
      expect(sent.body, contains('name="file"; filename="$name"'));
      expect(sent.body.toLowerCase(), contains('content-type: $want\r\n'));
      expect(sent.body, contains('\r\n\r\nAB\r\n'));
    });
  }

  for (final (status, fails) in [(200, false), (404, false), (500, true)]) {
    test('deleting a photo, $status', () {
      expect(
        api(status, '').deletePhoto(1),
        fails ? throwsA(isA<ApiException>()) : completes,
      );
    });
  }

  const suggestions = <(String, String?, bool, String?)>[
    ('{"status":"ready","name":" Drill ","quantity":2}', 'Drill', false, null),
    ('{"status":"pending"}', null, true, null),
    ('{"status":"stale"}', null, true, null),
    ('{"status":"stale","name":"Old"}', 'Old', true, null),
    ('{"status":"failed","error":"Boom"}', null, false, 'Boom'),
    ('{"status":"failed","error":"Boom","name":"Old"}', 'Old', false, 'Boom'),
    ('{"status":"failed"}', null, false, 'Unknown error'),
    ('{"status":"none"}', null, false, null),
  ];
  for (final (body, title, pending, failed) in suggestions) {
    test('suggestion $body', () async {
      final got = await api(200, body).suggestion(fromPhoto(1));
      expect(
        (got.found?.title, got.pending, got.failed),
        (title, pending, failed),
      );
    });
  }

  test('live updates address', () {
    expect(
      '${api(200, '', token: 'a+b').liveUpdates}',
      'wss://box.example/ws?token=a%2Bb',
    );
    expect(
      '${Api(Uri.parse('http://10.0.0.2:8083')).liveUpdates}',
      'ws://10.0.0.2:8083/ws',
    );
  });

  test('errors', () {
    expect(api(401, '').allRecords(), throwsA(isA<UnauthorizedException>()));
    expect(api(500, '').allRecords(), throwsA(isA<ApiException>()));
  });
}
