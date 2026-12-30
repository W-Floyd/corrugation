import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'inventory.dart';
import 'record_store.dart';

/// The AI's suggestions for the photos asked about, fetched as they are and kept current.
class Suggestions extends ChangeNotifier {
  Suggestions(this.store) {
    _events = store.events.listen((message) {
      final photo = suggestionFor(message);
      if (_known.containsKey(photo)) _fetch(photo!);
    });
  }

  final RecordStore store;
  late final StreamSubscription<String> _events;
  final _known = <int, Suggestion?>{};
  final _pending = <int>{};
  final _failures = <int, String>{};

  /// All the photos of the record that each photo asked about is the first of.
  final _sets = <int, List<int>>{};
  final _fetches = <int, int>{};
  bool _disposed = false;

  /// Null until there is one, which listeners hear about.
  Suggestion? operator [](int photo) {
    if (!_known.containsKey(photo)) {
      _known[photo] = null;
      _fetch(photo);
    }
    return _known[photo];
  }

  /// For a record that says nothing itself.
  Suggestion? of(Record r) {
    if (!r.blank || r.photos.isEmpty) return null;
    final first = r.photos.first;
    // It is made from all of them, so others make it out of date.
    if (_known.containsKey(first) && !listEquals(_sets[first], r.photos)) {
      _fetch(first);
    }
    _sets[first] = r.photos;
    return this[first];
  }

  /// The AI's name for a record without one.
  String? nameFor(Record r) => switch (of(r)?.title) {
    final title? when title.isNotEmpty => title,
    _ => null,
  };

  /// Whether the server is working on one for a record that says nothing itself, be it the first
  /// or to replace the one there is.
  bool pending(Record r) =>
      r.blank && r.photos.isNotEmpty && _pending.contains(r.photos.first);

  /// Why the server gave up on one for a record that says nothing itself.
  String? failure(Record r) =>
      r.blank && r.photos.isNotEmpty ? _failures[r.photos.first] : null;

  /// Has the server try again.
  Future<void> retry(Record r) async {
    final photo = r.photos.first;
    _failures.remove(photo);
    _pending.add(photo);
    notifyListeners();
    try {
      await store.api.retrySuggestion(photo);
    } catch (e) {
      if (_disposed) return;
      _pending.remove(photo);
      _failures[photo] = '$e';
      notifyListeners();
      return;
    }
    // It may be done already, its message come and gone.
    if (!_disposed) await _fetch(photo);
  }

  Future<void> _fetch(int photo) async {
    final fetch = _fetches[photo] = (_fetches[photo] ?? 0) + 1;
    try {
      final (:found, :pending, :failed) = await store.api.suggestion(photo);
      if (_disposed || fetch != _fetches[photo]) return;
      final before = (
        _known[photo],
        _pending.contains(photo),
        _failures[photo],
      );
      // Until a newer one is ready, the old one stays.
      _known[photo] = found ?? _known[photo];
      pending ? _pending.add(photo) : _pending.remove(photo);
      failed == null ? _failures.remove(photo) : _failures[photo] = failed;
      if (before != (_known[photo], pending, failed)) notifyListeners();
    } catch (_) {
      // Only a nicety; the next progress message tries again.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _events.cancel();
    super.dispose();
  }
}

/// The photo a `suggestion_progress:<job>:artifact:<photo>` message is about.
int? suggestionFor(String message) => message.startsWith('suggestion_progress:')
    ? int.tryParse(message.split(':').last)
    : null;
