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
    token: token,
    client: MockClient((r) async {
      onRequest?.call(r);
      return http.Response.bytes(utf8.encode(body), status);
    }),
  );

  for (final status in [200, 207]) {
    test('$status parses records', () async {
      late http.Request sent;
      final records = await api(
        status,
        '[{"ID":2,"ParentID":1,"Title":"Café","Quantity":3},{"ID":1}]',
        token: 'tok',
        onRequest: (r) => sent = r,
      ).search('a&b c');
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

  test('errors', () {
    expect(api(401, '').allRecords(), throwsA(isA<UnauthorizedException>()));
    expect(api(500, '').allRecords(), throwsA(isA<http.ClientException>()));
  });
}
