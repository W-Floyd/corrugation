import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'inventory.dart';
import 'record_store.dart';

/// The search showing, if any.
class RecordSearch extends ChangeNotifier {
  RecordSearch(this.store) {
    store.addListener(_refresh);
    _events = store.events.listen((message) {
      if (partial && message.startsWith('embedding_progress')) _checkSoon();
    });
  }

  final RecordStore store;
  late final StreamSubscription<String> _events;

  static const missingPhoto = 'filter:missing-image';
  static const onlyPhoto = 'filter:only-image';

  SearchKinds _kinds = const SearchKinds();
  SearchKinds get kinds => _kinds;

  /// Search everything, not just what is inside the container showing.
  bool _everywhere = false;
  bool get everywhere => _everywhere;

  String _query = '';
  int _container = 0;
  bool get active => _query.isNotEmpty;

  bool running = false;
  String? error;
  List<Record> results = const [];

  /// Whether the server was still indexing when it answered.
  bool partial = false;
  ({int done, int total})? indexing;

  /// Whether these are only text matches, because the full search failed.
  bool textOnly = false;

  int _runs = 0;
  Timer? _check;
  bool _repeated = false;

  int? get _within => _everywhere || _container == 0 ? null : _container;

  void show(String query, int container) {
    query = query.trim();
    if (query == _query && (query.isEmpty || container == _container)) return;
    _query = query;
    _container = container;
    _run();
  }

  void setKinds(SearchKinds kinds) {
    _kinds = kinds;
    _run();
  }

  void setEverywhere(bool everywhere) {
    _everywhere = everywhere;
    _run();
  }

  Future<void> _run({bool repeat = false}) async {
    final run = ++_runs;
    _check?.cancel();
    _check = null;
    _repeated = repeat;
    partial = false;
    indexing = null;
    textOnly = false;
    error = null;
    if (!repeat) results = const [];

    final words = _query
        .replaceAll(missingPhoto, '')
        .replaceAll(onlyPhoto, '')
        .trim();
    if (words.isEmpty) {
      running = false;
      // Only a filter, which needs no server.
      if (active) {
        results = _filter(store.inventory?.insideOf(_within ?? 0) ?? []);
      }
      notifyListeners();
      return;
    }

    running = !repeat;
    notifyListeners();
    try {
      final found = await _find(words);
      if (run != _runs) return;
      results = _filter(found.records);
      partial = found.partial;
      if (partial && !_repeated) _checkSoon();
    } catch (e) {
      if (run != _runs) return;
      error = '$e';
    }
    running = false;
    notifyListeners();
  }

  /// The server fails the whole search when its indexer is down, though text needs no indexer.
  Future<SearchResult> _find(String words) async {
    final run = _runs;
    final within = _within;
    try {
      return await store.api.search(words, within: within, kinds: _kinds);
    } on ApiException {
      const text = SearchKinds(
        meaning: false,
        photos: false,
        suggestions: false,
      );
      if (!_kinds.text || _kinds == text) rethrow;
      final found = await store.api.search(words, within: within, kinds: text);
      if (run == _runs) textOnly = true;
      return found;
    }
  }

  List<Record> _filter(List<Record> records) {
    final wanted = _query.contains(missingPhoto)
        ? false
        : _query.contains(onlyPhoto)
        ? true
        : null;
    return [
      for (final r in records)
        if (wanted == null || r.photos.isNotEmpty == wanted) r,
    ];
  }

  /// Follows the indexing and, when it finishes, repeats the search once for what it missed.
  void _checkSoon() => _check ??= Timer(const Duration(seconds: 1), () async {
    final run = _runs;
    try {
      final now = await store.api.indexing(within: _within, kinds: _kinds);
      if (run != _runs) return;
      indexing = now;
      _check = null;
      if (now.done == now.total) {
        await _run(repeat: true);
      } else {
        notifyListeners();
      }
    } catch (_) {
      // The next progress message tries again.
      if (run == _runs) _check = null;
    }
  });

  /// Drops results deleted since. Scores live on the results, so they aren't swapped for fresh
  /// records.
  void _refresh() {
    final inventory = store.inventory;
    if (inventory == null || results.isEmpty) return;
    final kept = [
      for (final r in results)
        if (inventory[r.id] != null) r,
    ];
    if (kept.length == results.length) return;
    results = kept;
    notifyListeners();
  }

  @override
  void dispose() {
    _runs++;
    _check?.cancel();
    _events.cancel();
    store.removeListener(_refresh);
    super.dispose();
  }
}
