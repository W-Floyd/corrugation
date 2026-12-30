import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'inventory.dart';
import 'record_store.dart';

/// The AI's suggestions for what was asked about, fetched as they are and kept current.
class Suggestions extends ChangeNotifier {
  Suggestions(this.store) {
    _events = store.events.listen((message) {
      final source = suggestionFor(message);
      if (source != null && _known.containsKey(source)) _fetch(source);
    });
  }

  final RecordStore store;
  late final StreamSubscription<String> _events;
  final _known = <SuggestionSource, Suggestion?>{};
  final _pending = <SuggestionSource>{};
  final _failures = <SuggestionSource, String>{};

  /// Containers with nothing in them to go by.
  final _none = <SuggestionSource>{};

  /// What each was made from: all the photos of the record, or all that is in it.
  final _made = <SuggestionSource, Object>{};
  final _fetches = <SuggestionSource, int>{};
  bool _disposed = false;

  Inventory? _printed;
  final _prints = <int, int>{};

  /// Changes with anything in [r] that names may be made from.
  int _contentsOf(Inventory inventory, Record r) {
    if (_printed != inventory) {
      _printed = inventory;
      _prints.clear();
    }
    return _prints[r.id] ??= Object.hashAll([
      for (final c in inventory.insideOf(r.id))
        Object.hash(
          c.id,
          c.parentId,
          c.title,
          c.description,
          c.unsuggested,
          Object.hashAll(c.photos),
        ),
    ]);
  }

  /// What to name [r] from, if it lacks a name: what is in it, or else its photos.
  SuggestionSource? _sourceFor(Record r) {
    if (r.unsuggested || (r.title ?? '').trim().isNotEmpty) return null;
    final inventory = store.inventory;
    if (inventory != null && inventory.childrenOf(r.id).isNotEmpty) {
      final source = fromContents(r.id);
      _keep(source, _contentsOf(inventory, r));
      if (!_none.contains(source)) return source;
    }
    if (!r.blank || r.photos.isEmpty) return null;
    // It is made from all of them, so others make it out of date.
    final source = fromPhoto(r.photos.first);
    _keep(source, Object.hashAll(r.photos));
    return source;
  }

  /// Fetches it when first asked about, and when [from] is no longer the same.
  void _keep(SuggestionSource source, Object from) {
    if (_known.containsKey(source) && _made[source] == from) return;
    _known.putIfAbsent(source, () => null);
    _made[source] = from;
    _fetch(source);
  }

  /// For a record without a name. Null until there is one, which listeners hear about.
  Suggestion? of(Record r) => _known[_sourceFor(r)];

  /// The AI's name for a record without one, after the reference number on its label.
  String? nameFor(Record r) => switch (of(r)?.title) {
    final title? when title.isNotEmpty => [
      if ((r.ref ?? '').trim().isNotEmpty) r.ref!.trim(),
      title,
    ].join(' · '),
    _ => null,
  };

  /// Whether the server is working on one for a record without a name, be it the first or to
  /// replace the one there is.
  bool pending(Record r) => _pending.contains(_sourceFor(r));

  /// Why the server gave up on one for a record without a name.
  String? failure(Record r) => _failures[_sourceFor(r)];

  /// Has the server try again.
  Future<void> retry(Record r) async {
    final source = _sourceFor(r);
    if (source == null) return;
    _failures.remove(source);
    _pending.add(source);
    notifyListeners();
    try {
      await store.api.retrySuggestion(source);
    } catch (e) {
      if (_disposed) return;
      _pending.remove(source);
      _failures[source] = '$e';
      notifyListeners();
      return;
    }
    // It may be done already, its message come and gone.
    if (!_disposed) await _fetch(source);
  }

  Future<void> _fetch(SuggestionSource source) async {
    final fetch = _fetches[source] = (_fetches[source] ?? 0) + 1;
    (Suggestion?, bool, String?, bool) state() => (
      _known[source],
      _pending.contains(source),
      _failures[source],
      _none.contains(source),
    );
    var before = state();
    try {
      final (:found, :pending, :failed) = await store.api.suggestion(source);
      if (_disposed || fetch != _fetches[source]) return;
      before = state();
      final none = found == null && !pending && failed == null;
      // Until a newer one is ready, the old one stays.
      _known[source] = none ? null : found ?? _known[source];
      pending ? _pending.add(source) : _pending.remove(source);
      failed == null ? _failures.remove(source) : _failures[source] = failed;
      none ? _none.add(source) : _none.remove(source);
    } catch (_) {
      // Only a nicety; the next progress message tries again. Older servers only know of photos.
      if (_disposed || fetch != _fetches[source]) return;
      if (_known[source] == null && source.kind == 'record') _none.add(source);
    }
    if (before != state()) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _events.cancel();
    super.dispose();
  }
}

/// What a `suggestion_progress:<job>:<kind>:<id>` message is about.
SuggestionSource? suggestionFor(String message) => switch (message.split(':')) {
  ['suggestion_progress', _, final kind, final id] => switch (int.tryParse(
    id,
  )) {
    final id? => (kind: kind, id: id),
    _ => null,
  },
  _ => null,
};
