import 'label_link.dart';

class Record {
  const Record({
    required this.id,
    this.parentId,
    this.ref,
    this.title,
    this.description,
    this.quantity,
    this.photos = const [],
    this.unsuggested = false,
    this.photoScore,
    this.textScore,
    this.suggestionScore,
  });

  factory Record.fromJson(Map<String, dynamic> json) => Record(
    id: json['ID'] as int,
    parentId: json['ParentID'] as int?,
    ref: json['ReferenceNumber'] as String?,
    title: json['Title'] as String?,
    description: json['Description'] as String?,
    quantity: json['Quantity'] as int?,
    photos: [
      for (final a in json['Artifacts'] as List? ?? const [])
        (a as Map<String, dynamic>)['ID'] as int,
    ],
    unsuggested: json['ExcludeFromSuggestionSearch'] == true,
    photoScore: (json['SearchConfidenceImage'] as num?)?.toDouble(),
    textScore: (json['SearchConfidenceText'] as num?)?.toDouble(),
    suggestionScore: (json['SearchConfidenceSuggestion'] as num?)?.toDouble(),
  );

  final int id;
  final int? parentId;
  final String? ref;
  final String? title;
  final String? description;
  final int? quantity;

  /// Artifact IDs.
  final List<int> photos;

  /// Kept out of the search of AI suggestions.
  final bool unsuggested;

  /// How well it matched, from 0 to 1; only on search results.
  final double? photoScore;
  final double? textScore;
  final double? suggestionScore;

  /// This, with the scores of [match], an older copy from a search.
  Record scoredAs(Record match) => Record(
    id: id,
    parentId: parentId,
    ref: ref,
    title: title,
    description: description,
    quantity: quantity,
    photos: photos,
    unsuggested: unsuggested,
    photoScore: match.photoScore,
    textScore: match.textScore,
    suggestionScore: match.suggestionScore,
  );

  /// Nothing written about it, so the AI's suggestion may stand in.
  bool get blank =>
      !unsuggested &&
      [title, description, ref].every((s) => (s ?? '').trim().isEmpty);

  String get name {
    for (final s in [title, ref]) {
      if (s != null && s.trim().isNotEmpty) return s.trim();
    }
    return '#$id';
  }
}

/// What can be written about a record.
class RecordFields {
  const RecordFields({
    this.title = '',
    this.ref = '',
    this.description = '',
    this.quantity,
    this.parentId,
    this.unsuggested = false,
  });

  RecordFields.of(Record r)
    : title = r.title ?? '',
      ref = r.ref ?? '',
      description = r.description ?? '',
      quantity = r.quantity,
      parentId = r.parentId,
      unsuggested = r.unsuggested;

  /// The inverse of [toJson].
  RecordFields.fromJson(Map<String, dynamic> json)
    : this.of(Record.fromJson({...json, 'ID': 0}));

  final String title;
  final String ref;
  final String description;
  final int? quantity;
  final int? parentId;
  final bool unsuggested;

  /// These, with anything unchanged [since] taken from [current], so that saving a form doesn't
  /// undo what happened elsewhere while it was open.
  RecordFields onto(RecordFields current, {required RecordFields since}) =>
      RecordFields(
        title: title == since.title ? current.title : title,
        ref: ref == since.ref ? current.ref : ref,
        description: description == since.description
            ? current.description
            : description,
        quantity: quantity == since.quantity ? current.quantity : quantity,
        parentId: parentId == since.parentId ? current.parentId : parentId,
        unsuggested: unsuggested == since.unsuggested
            ? current.unsuggested
            : unsuggested,
      );

  RecordFields withRef(String ref) => RecordFields(
    title: title,
    ref: ref,
    description: description,
    quantity: quantity,
    parentId: parentId,
    unsuggested: unsuggested,
  );

  /// Blanks as null, which clears them.
  Map<String, Object?> toJson() => {
    'Title': _text(title),
    'ReferenceNumber': _text(ref),
    'Description': _text(description),
    'Quantity': quantity,
    // Left out means the top level.
    if (parentId != null && parentId != 0) 'ParentID': parentId,
    'ExcludeFromSuggestionSearch': unsuggested,
  };

  static String? _text(String s) => s.trim().isEmpty ? null : s.trim();

  @override
  bool operator ==(Object other) =>
      other is RecordFields &&
      other.title == title &&
      other.ref == ref &&
      other.description == description &&
      other.quantity == quantity &&
      other.parentId == parentId &&
      other.unsuggested == unsuggested;

  @override
  int get hashCode =>
      Object.hash(title, ref, description, quantity, parentId, unsuggested);
}

/// By title, then reference number, then ID; records missing one sort after those that have it.
int compareRecords(Record a, Record b) {
  for (final (x, y) in [(a.title, b.title), (a.ref, b.ref)]) {
    final p = x?.trim() ?? '';
    final q = y?.trim() ?? '';
    if (p.isEmpty != q.isEmpty) return p.isEmpty ? 1 : -1;
    final c = compareNatural(p, q);
    if (c != 0) return c;
  }
  return a.id.compareTo(b.id);
}

final _chunks = RegExp(r'\d+|\D+');

/// Ignores case and orders numbers by value: "Box 9" before "box 10".
int compareNatural(String a, String b) {
  final x = _chunks.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = _chunks.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = BigInt.tryParse(x[i]);
    final n = BigInt.tryParse(y[i]);
    final c = m != null && n != null ? m.compareTo(n) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// All records, indexed for resolving labels and finding what is inside them.
class Inventory {
  Inventory(Iterable<Record> records) {
    for (final r in records) {
      _byId[r.id] = r;
      final ref = normalizeRef(r.ref ?? '');
      if (ref.isNotEmpty) _byRef.putIfAbsent(ref, () => r);
    }
    for (final r in _byId.values) {
      (_children[r.parentId ?? 0] ??= []).add(r);
    }
    for (final c in _children.values) {
      c.sort(compareRecords);
    }
  }

  final Map<int, Record> _byId = {};
  final Map<String, Record> _byRef = {};
  final Map<int, List<Record>> _children = {};

  late final Map<int, Record> _byPhoto = {
    for (final r in _byId.values)
      for (final photo in r.photos) photo: r,
  };

  Record? operator [](int id) => _byId[id];

  /// The record a photo is of.
  Record? withPhoto(int photo) => _byPhoto[photo];

  Record? resolve(LabelLink link) =>
      link.id != null ? _byId[link.id] : _byRef[link.ref];

  /// Whether a record other than [except] has [ref], compared as the server does.
  bool refTaken(String ref, {int? except}) =>
      ref.trim().isNotEmpty &&
      _byId.values.any((r) => r.id != except && r.ref == ref.trim());

  /// Every reference number but [except]'s.
  Iterable<String> refs({int? except}) => [
    for (final r in _byId.values)
      if (r.id != except) ?r.ref,
  ];

  /// Whether [r] can be moved into [id], which it isn't in already; 0 is the top level.
  bool canHold(int id, Record r) =>
      id != r.id &&
      id != (_byId[r.id]?.parentId ?? 0) &&
      !containersOf(id).any((c) => c.id == r.id);

  /// Where [r] could be moved: anywhere but into itself. Containers come first, or, when
  /// searching, an exact reference number or ID, then title matches.
  List<Record> homesFor(Record r, [String query = '']) {
    final not = {r.id, for (final inside in insideOf(r.id)) inside.id};
    final wanted = normalizeRef(query);
    if (wanted.isEmpty) {
      final all = _byId.values.where((h) => !not.contains(h.id)).toList()
        ..sort(compareRecords);
      return [
        ...all.where((h) => childrenOf(h.id).isNotEmpty),
        ...all.where((h) => childrenOf(h.id).isEmpty),
      ];
    }
    return {
      ?_byRef[wanted],
      ?_byId[int.tryParse(wanted)],
      ...search(query),
    }.where((h) => !not.contains(h.id)).toList();
  }

  /// What is directly inside [id]; 0 is the top level.
  List<Record> childrenOf(int id) => _children[id] ?? const [];

  /// Site query showing [r]: its contents, or, when it has none, [r] picked out in its container.
  Map<String, String> linkTo(Record r) => childrenOf(r.id).isNotEmpty
      ? {'r': '${r.id}'}
      // `r` is the fallback for a site that predates `i`.
      : {if (r.parentId != null) 'r': '${r.parentId}', 'i': '${r.id}'};

  /// Containers of [id], outermost first. Safe on cyclic or dangling parents.
  List<Record> containersOf(int id) {
    final seen = {id};
    final out = <Record>[];
    var parent = _byId[_byId[id]?.parentId];
    while (parent != null && seen.add(parent.id)) {
      out.add(parent);
      parent = _byId[parent.parentId];
    }
    return out.reversed.toList();
  }

  /// Everything inside [id] at any depth.
  List<Record> insideOf(int id) {
    final seen = {id};
    final out = <Record>[];
    void add(int id) {
      for (final r in childrenOf(id)) {
        if (!seen.add(r.id)) continue;
        out.add(r);
        add(r.id);
      }
    }

    add(id);
    return out;
  }

  /// Maps every record that is, or contains at any depth, one of [targets] to those targets.
  Map<int, List<Record>> holdersOf(Iterable<int> targets) {
    final out = <int, List<Record>>{};
    for (final id in targets.toSet()) {
      final target = _byId[id];
      if (target == null) continue;
      for (final r in [target, ...containersOf(id)]) {
        (out[r.id] ??= []).add(target);
      }
    }
    return out;
  }

  /// Records containing every word of [query], title matches first.
  List<Record> search(String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+'))
      ..removeWhere((w) => w.isEmpty);
    if (words.isEmpty) return const [];
    final inTitle = <Record>[];
    final elsewhere = <Record>[];
    for (final r in _byId.values) {
      final title = (r.title ?? '').toLowerCase();
      final all = '$title\n${r.ref ?? ''}\n${r.description ?? ''}'
          .toLowerCase();
      if (words.every(title.contains)) {
        inTitle.add(r);
      } else if (words.every(all.contains)) {
        elsewhere.add(r);
      }
    }
    return [...inTitle, ...elsewhere];
  }
}
