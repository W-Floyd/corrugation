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
  Suggestion? of(Record r) =>
      r.blank && r.photos.isNotEmpty ? this[r.photos.first] : null;

  /// The AI's name for a record without one.
  String? nameFor(Record r) => switch (of(r)?.title) {
    final title? when title.isNotEmpty => title,
    _ => null,
  };

  /// Whether the server is still working on the first one for [photo].
  bool pending(int photo) => _pending.contains(photo);

  Future<void> _fetch(int photo) async {
    try {
      final found = await store.api.suggestion(photo);
      if (_disposed) return;
      if (found != null) {
        _known[photo] = found;
        _pending.remove(photo);
        // Until a newer one is ready, the old one will do.
      } else if (_known[photo] != null || !_pending.add(photo)) {
        return;
      }
      notifyListeners();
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
