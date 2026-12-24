import 'dart:async';

import 'package:corrugation/lan_switch.dart';
import 'package:corrugation/session.dart';
import 'package:corrugation/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final server = Uri.parse('https://box.example');
  final lan = Uri.parse('http://10.0.0.2:8083');
  const config = '{"enabled":true}';

  // What the Wi-Fi is called, what is at the LAN address, and where that leads.
  final cases = <(String, List<String?>, http.Response?, String)>[
    ('at home', ['Home'], http.Response(config, 200), 'http://10.0.0.2:8083'),
    (
      'on mobile data',
      [null],
      http.Response(config, 200),
      'https://box.example',
    ),
    ('elsewhere', ['Cafe'], http.Response(config, 200), 'https://box.example'),
    (
      'similar name',
      ['home'],
      http.Response(config, 200),
      'https://box.example',
    ),
    (
      'after leaving',
      ['Home', null],
      http.Response(config, 200),
      'https://box.example',
    ),
    ('nothing there', ['Home'], null, 'https://box.example'),
    (
      'some other machine',
      ['Home'],
      http.Response('<html>', 200),
      'https://box.example',
    ),
    (
      'some other API',
      ['Home'],
      http.Response('{}', 200),
      'https://box.example',
    ),
    (
      'a broken server',
      ['Home'],
      http.Response(config, 502),
      'https://box.example',
    ),
  ];
  for (final (name, wifi, answer, want) in cases) {
    testWidgets(name, (tester) async {
      final names = StreamController<String?>();
      final probes = <http.Request>[];
      final session = Session(
        server,
        token: 'tok',
        saveToken: (_) async {},
        client: MockClient((r) async {
          if (r.url.host != lan.host) return http.Response('{}', 200);
          probes.add(r);
          return answer ?? (throw http.ClientException('refused'));
        }),
      );
      await session.start();
      final lanSwitch = LanSwitch(
        session,
        Settings(server: server, lan: (wifi: 'Home', server: lan)),
        wifiNames: () => names.stream,
      )..start();
      for (final n in wifi) {
        names.add(n);
        await tester.pump();
      }
      await tester.pump();
      expect('${session.address}', want);
      expect(session.token, 'tok');
      expect(probes, wifi.contains('Home') ? hasLength(1) : isEmpty);
      for (final p in probes) {
        expect(p.headers.containsKey('Authorization'), isFalse);
      }

      lanSwitch.stop();
      expect('${session.address}', 'https://box.example');
      session.dispose();
    });
  }

  testWidgets('follows the LAN server coming and going', (tester) async {
    var up = false;
    final session = Session(
      server,
      token: 'tok',
      saveToken: (_) async {},
      client: MockClient((_) async => http.Response(config, up ? 200 : 502)),
    );
    await session.start();
    final lanSwitch = LanSwitch(
      session,
      Settings(server: server, lan: (wifi: 'Home', server: lan)),
      wifiNames: () => Stream.value('Home'),
    )..start();
    await tester.pump();
    expect(session.address, server);
    for (final now in [true, false]) {
      up = now;
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(session.address, now ? lan : server);
    }
    lanSwitch.stop();
    session.dispose();
  });
}
