import 'dart:convert';

import 'package:corrugation/api.dart';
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
