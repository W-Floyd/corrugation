import 'package:corrugation/label_link.dart';
import 'package:corrugation/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sites = {'box.example', '192.168.1.5:8083'};

  const cases = <(String, String, LabelLink?)>[
    ('reference', 'https://box.example/?l=CZM1', LabelLink.ref('czm1')),
    (
      'trimmed like the site',
      ' https://box.example/?l=%20Ab%20 ',
      LabelLink.ref('ab'),
    ),
    ('no path', 'https://box.example?l=CZM1', LabelLink.ref('czm1')),
    ('host case', 'HTTPS://BOX.EXAMPLE/?l=CZM1', LabelLink.ref('czm1')),
    ('http, same site', 'http://box.example/?l=CZM1', LabelLink.ref('czm1')),
    ('id', 'https://box.example/?r=42', LabelLink.id(42)),
    ('legacy id', 'https://box.example/?record=42', LabelLink.id(42)),
    (
      'id wins over reference',
      'https://box.example/?l=A&r=42',
      LabelLink.id(42),
    ),
    (
      'first repeated value',
      'https://box.example/?l=A&l=B',
      LabelLink.ref('a'),
    ),
    ('LAN port', 'http://192.168.1.5:8083/?r=7', LabelLink.id(7)),
    ('top level', 'https://box.example/?r=0', null),
    ('no record', 'https://box.example/settings', null),
    ('empty reference', 'https://box.example/?l=', null),
    ('non-numeric id', 'https://box.example/?r=4x', null),
    ('negative id', 'https://box.example/?r=-4', null),
    ('overflowing id', 'https://box.example/?r=99999999999999999999', null),
    ('other host', 'https://evil.example/?l=CZM1', null),
    ('host as userinfo', 'https://box.example@evil.example/?l=CZM1', null),
    ('host as prefix', 'https://box.example.evil.example/?l=CZM1', null),
    (
      'host in query',
      'https://evil.example/?u=https://box.example/&l=CZM1',
      null,
    ),
    ('other port', 'https://box.example:8443/?l=CZM1', null),
    ('LAN without its port', 'http://192.168.1.5/?r=7', null),
    ('other scheme', 'javascript://box.example/?l=CZM1', null),
    (
      'stray percent, as browsers read it',
      'https://box.example/?l=%',
      LabelLink.ref('%'),
    ),
    ('bad UTF-8', 'https://box.example/?l=%FF', null),
    ('plain text', 'CZM1', null),
    ('empty', '', null),
  ];
  for (final (name, raw, want) in cases) {
    test(
      'parseLabelLink: $name',
      () => expect(parseLabelLink(raw, sites), want),
    );
  }

  const siteCases = <(String, String?)>[
    ('box.example', 'https://box.example'),
    (' https://box.example/?r=4 ', 'https://box.example'),
    ('http://192.168.1.5:8083/', 'http://192.168.1.5:8083'),
    ('192.168.1.5:8083', 'https://192.168.1.5:8083'),
    ('https://user:pw@box.example', 'https://box.example'),
    ('', null),
    ('two words', null),
    ('ftp://box.example', null),
    ('https://', null),
  ];
  for (final (input, want) in siteCases) {
    test(
      'parseSite: "$input"',
      () => expect(parseSite(input)?.toString(), want),
    );
  }
}
