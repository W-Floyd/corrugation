import 'dart:convert';

import 'package:corrugation/sign_in.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const config =
    '{"enabled":true,"clientId":"cid","authorizationEndpoint":"https://id.example/authorize",'
    '"tokenEndpoint":"https://id.example/token"}';

void main() {
  final server = Uri.parse('https://box.example');
  Future<SignIn> start([String body = config]) => SignIn.start(
    server,
    client: MockClient((r) async {
      expect('${r.url}', 'https://box.example/api/auth/config');
      return http.Response(body, 200);
    }),
  );
  Uri callback(String query) =>
      Uri.parse('space.notmy.corrugation:/callback?$query');

  test('round trip proves possession of the verifier', () async {
    final signIn = await start();
    final sent = signIn.authorizationUrl.queryParameters;
    expect(signIn.authorizationUrl.host, 'id.example');
    expect(sent['redirect_uri'], 'space.notmy.corrugation:/callback');
    expect(sent['code_challenge_method'], 'S256');
    late Map<String, String> form;
    final token = await signIn.finish(
      callback('code=abc&state=${sent['state']}'),
      client: MockClient((r) async {
        expect('${r.url}', 'https://id.example/token');
        form = r.bodyFields;
        return http.Response('{"access_token":"jwt","id_token":"other"}', 200);
      }),
    );
    expect(token, 'jwt');
    expect(form['code'], 'abc');
    expect(form['client_id'], 'cid');
    expect(form['redirect_uri'], 'space.notmy.corrugation:/callback');
    final digest = sha256.convert(ascii.encode(form['code_verifier']!)).bytes;
    expect('${sent['code_challenge']}=', base64UrlEncode(digest));
  });

  final rejected = <(String, String Function(String state))>[
    ('forged state', (s) => 'code=abc&state=x$s'),
    ('missing state', (s) => 'code=abc'),
    ('provider error', (s) => 'error=access_denied&state=$s'),
  ];
  for (final (name, query) in rejected) {
    test('rejects $name without contacting the provider', () async {
      final signIn = await start();
      final state = signIn.authorizationUrl.queryParameters['state']!;
      await expectLater(
        signIn.finish(
          callback(query(state)),
          client: MockClient((_) async => fail('must not send the code')),
        ),
        throwsA(isA<SignInException>()),
      );
    });
  }

  test('each attempt is unique', () async {
    final a = (await start()).authorizationUrl.queryParameters;
    final b = (await start()).authorizationUrl.queryParameters;
    expect(a['state'], isNot(b['state']));
    expect(a['code_challenge'], isNot(b['code_challenge']));
  });

  test('server without a provider', () {
    expect(start('{"enabled":false}'), throwsA(isA<SignInException>()));
  });
}
