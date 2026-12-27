import 'inventory.dart';
import 'label_link.dart';

// Mirrors frontend/src/labels.ts.

/// A label's code, for its QR code and barcode, and what to print beside them if not the code.
typedef Label = ({String code, String? text});

/// One label a line: a code, then optionally a tab or "|" and what to print beside it.
List<Label> parseLabels(String list) {
  final out = <Label>[];
  for (final line in list.split('\n')) {
    final at = line.indexOf(RegExp(r'[\t|]'));
    final code = (at < 0 ? line : line.substring(0, at)).trim();
    final text = at < 0 ? '' : line.substring(at + 1).trim();
    if (code.isEmpty) continue;
    out.add((code: code, text: text.isEmpty ? null : text));
  }
  return out;
}

/// Appends labels, leaving out codes the list already has.
String addLabels(String list, Iterable<Label> labels) {
  final have = {for (final l in parseLabels(list)) l.code};
  return [
    list.trimRight(),
    for (final l in labels)
      if (!have.contains(l.code))
        l.text == null ? l.code : '${l.code} | ${l.text}',
  ].where((s) => s.isNotEmpty).join('\n');
}

final _numbered = RegExp(r'^(.*?)(\d{1,9})$');

/// [count] codes counting up from [first], keeping its leading zeros; none if it has no number.
List<String> runOfCodes(String first, int count) {
  final m = _numbered.firstMatch(first.trim());
  if (m == null) return const [];
  final digits = m[2]!;
  return [
    for (var i = 0; i < count; i++)
      '${m[1]}${'${int.parse(digits) + i}'.padLeft(digits.length, '0')}',
  ];
}

/// The code after the highest in the largest series of reference numbers.
String nextInSeries(Iterable<String> refs) {
  final series = <String, List<String>>{};
  for (final ref in refs) {
    final m = _numbered.firstMatch(ref.trim());
    if (m != null) (series[m[1]!] ??= []).add(m[2]!);
  }
  if (series.isEmpty) return '';
  final best = series.entries.reduce(
    (a, b) => b.value.length > a.value.length ? b : a,
  );
  final highest = best.value.reduce(
    (a, b) => int.parse(b) > int.parse(a) ? b : a,
  );
  return runOfCodes('${best.key}$highest', 2)[1];
}

/// The code after the highest that is [prefix] and a number; null if there are none. Ignores
/// case, as links to records do.
String? nextWithPrefix(String prefix, Iterable<String> refs) {
  final wanted = normalizeRef(prefix);
  if (wanted.isEmpty) return null;
  RegExpMatch? highest;
  for (final ref in refs) {
    final m = _numbered.firstMatch(ref.trim());
    if (m == null || normalizeRef(m[1]!) != wanted) continue;
    if (highest == null || int.parse(m[2]!) > int.parse(highest[2]!)) {
      highest = m;
    }
  }
  return highest == null ? null : runOfCodes(highest[0]!, 2)[1];
}

/// Labels for the records that have a reference number, which the QR code leads to.
List<Label> labelsFor(Iterable<Record> records, {bool names = false}) => [
  for (final r in records)
    if ((r.ref ?? '').trim() case final code when code.isNotEmpty)
      (
        code: code,
        text: switch ((r.title ?? '').replaceAll(RegExp(r'\s+'), ' ').trim()) {
          final title when names && title.isNotEmpty => title,
          _ => null,
        },
      ),
];
