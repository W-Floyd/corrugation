/// The record a label's QR code names: by reference number (`?l=`) or ID (`?r=`).
class LabelLink {
  const LabelLink.ref(String this.ref, {String? written})
    : id = null,
      written = written ?? ref;
  const LabelLink.id(int this.id) : ref = null, written = null;

  /// In lower case, as labels lead to records whatever the case.
  final String? ref;

  /// [ref] as the label has it.
  final String? written;
  final int? id;

  @override
  bool operator ==(Object other) =>
      other is LabelLink && other.ref == ref && other.id == id;

  @override
  int get hashCode => Object.hash(ref, id);

  @override
  String toString() => written ?? '#$id';
}

/// Host plus any non-default port, so http and https forms of a site compare equal.
String siteKey(Uri uri) {
  final standard =
      (uri.scheme == 'http' && uri.port == 80) ||
      (uri.scheme == 'https' && uri.port == 443);
  return standard ? uri.host : '${uri.host}:${uri.port}';
}

String normalizeRef(String ref) => ref.trim().toLowerCase();

/// Parses a scanned QR payload; null unless it links to a record on one of [sites].
///
/// Mirrors how RecordsView.vue reads its URL: `r`, then legacy `record`, then `l`.
LabelLink? parseLabelLink(String raw, Set<String> sites) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return null;
  }
  if (!sites.contains(siteKey(uri))) return null;

  final Map<String, List<String>> query;
  try {
    query = uri.queryParametersAll;
  } catch (_) {
    // Malformed percent-encoding throws more than one type.
    return null;
  }
  final id = query['r']?.first ?? query['record']?.first;
  if (id != null && id.isNotEmpty) {
    if (!RegExp(r'^\d{1,15}$').hasMatch(id)) return null;
    final n = int.parse(id);
    return n == 0 ? null : LabelLink.id(n);
  }
  final ref = (query['l']?.first ?? '').trim();
  return ref.isEmpty ? null : LabelLink.ref(normalizeRef(ref), written: ref);
}
