import 'label_link.dart';

class Record {
  const Record({
    required this.id,
    this.parentId,
    this.ref,
    this.title,
    this.description,
    this.quantity,
  });

  factory Record.fromJson(Map<String, dynamic> json) => Record(
    id: json['ID'] as int,
    parentId: json['ParentID'] as int?,
    ref: json['ReferenceNumber'] as String?,
    title: json['Title'] as String?,
    description: json['Description'] as String?,
    quantity: json['Quantity'] as int?,
  );

  final int id;
  final int? parentId;
  final String? ref;
  final String? title;
  final String? description;
  final int? quantity;

  String get name {
    for (final s in [title, ref]) {
      if (s != null && s.trim().isNotEmpty) return s.trim();
    }
    return '#$id';
  }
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
      if (r.parentId != null) (_children[r.parentId!] ??= []).add(r);
    }
    for (final c in _children.values) {
      c.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
  }

  final Map<int, Record> _byId = {};
  final Map<String, Record> _byRef = {};
  final Map<int, List<Record>> _children = {};

  Record? operator [](int id) => _byId[id];

  Record? resolve(LabelLink link) =>
      link.id != null ? _byId[link.id] : _byRef[link.ref];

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
