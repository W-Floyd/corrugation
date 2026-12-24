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

  /// The record to find others like, instead of a query.
  int? _like;

  /// The photo to find records like, instead of a query.
  Uint8List? _photo;

  bool get byPhoto => _like != null || _photo != null;
  bool get active => byPhoto || _query.isNotEmpty;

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

  void show(String query, int container, {int? like, Uint8List? photo}) {
    query = like != null || photo != null ? '' : query.trim();
    if (query == _query &&
        like == _like &&
        identical(photo, _photo) &&
        (query.isEmpty || container == _container)) {
      return;
    }
    _query = query;
    _like = like;
    _photo = photo;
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

  /// The query without its filters.
  String get _words =>
      _query.replaceAll(missingPhoto, '').replaceAll(onlyPhoto, '').trim();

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

    final words = _words;
    if (words.isEmpty && !byPhoto) {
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
    if (_photo case final photo?) return store.api.searchByPhoto(photo);
    if (_like case final id?) return store.api.similarTo(id);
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
      final now = await (byPhoto
          ? store.api.indexing(kinds: const SearchKinds(meaning: false))
          : store.api.indexing(within: _within, kinds: _kinds));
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

  /// Shows changes to the results, dropping those deleted or no longer matching a filter.
  void _refresh() {
    final inventory = store.inventory;
    if (inventory == null || !active) return;
    results = _filter(
      _words.isEmpty && !byPhoto
          ? inventory.insideOf(_within ?? 0)
          : [for (final r in results) ?inventory[r.id]?.scoredAs(r)],
    );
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
