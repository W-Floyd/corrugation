import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'platform.dart';

/// A new item, or more photos for one the server has, on its way there.
class Upload {
  Upload._(this.fields, this._record, this.name, this.photos);

  /// What the new item is to say; null if only photos are being added.
  final RecordFields? fields;

  /// What to call it. Blank for an item that is only photos.
  final String name;

  /// More can be added until it is done.
  final List<NewPhoto> photos;

  /// How many of [photos] the server has put on the record.
  int _sent = 0;
  int? _record;
  String? _error;
  final _done = Completer<int>();

  /// The record's ID, once it has one.
  int? get record => _record;

  /// Why it failed. It stays until retried or discarded.
  String? get error => _error;

  /// Completes with the record's ID; never, if discarded.
  Future<int> get done => _done.future;
}

/// Sends new items and photos one at a time, so that nobody has to wait for them.
class Uploads extends ChangeNotifier {
  Uploads(this._api);

  final Api _api;
  final _all = <Upload>[];

  /// Shows what has been sent.
  Future<void> Function()? refresh;

  bool _running = false;
  bool _disposed = false;

  /// In the order they are sent.
  List<Upload> get all => List.unmodifiable(_all);
  bool get isEmpty => _all.isEmpty;

  Iterable<Upload> get failed => _all.where((u) => u._error != null);

  /// New items on their way into a record; 0 is the top level.
  List<Upload> into(int parent) => [
    for (final u in _all)
      if (u.fields case final f? when (f.parentId ?? 0) == parent) u,
  ];

  /// Whether photos are on their way to a record.
  bool isAddingTo(int record) =>
      _all.any((u) => u._record == record && u._error == null);

  /// The reference numbers of new items other than [except].
  Iterable<String> refs({Upload? except}) => [
    for (final u in _all)
      if (u != except)
        if (u.fields?.ref.trim() case final ref? when ref.isNotEmpty) ref,
  ];

  Upload add(RecordFields fields, List<NewPhoto> photos) {
    final title = fields.title.trim();
    return _add(
      Upload._(fields, null, title.isEmpty ? fields.ref.trim() : title, [
        ...photos,
      ]),
    );
  }

  /// Null if they joined others already on their way to it.
  Upload? addPhotos(Record record, List<NewPhoto> photos) {
    final now = _all.where((u) => u._record == record.id).firstOrNull;
    if (now == null) {
      return _add(Upload._(null, record.id, record.name, [...photos]));
    }
    addTo(now, photos);
    return null;
  }

  /// False if it is no longer on its way.
  bool addTo(Upload upload, List<NewPhoto> photos) {
    if (!_all.contains(upload)) return false;
    upload.photos.addAll(photos);
    upload._error = null;
    _changed();
    start();
    return true;
  }

  Upload _add(Upload upload) {
    _all.add(upload);
    _changed();
    start();
    return upload;
  }

  void retry() {
    for (final u in _all) {
      u._error = null;
    }
    _changed();
    start();
  }

  void discard(Upload upload) {
    _all.remove(upload);
    _changed();
  }

  void clear() {
    _all.clear();
    _changed();
  }

  /// Sends whatever hasn't failed.
  Future<void> start() async {
    if (_running) return;
    _running = true;
    while (!_disposed) {
      final next = _all.where((u) => u._error == null).firstOrNull;
      if (next == null) break;
      try {
        await _send(next);
      } on UnauthorizedException {
        // Started again once signed in.
        break;
      } catch (e) {
        next._error = '$e';
      }
      _changed();
    }
    _running = false;
  }

  Future<void> _send(Upload u) async {
    while (_all.contains(u) &&
        (u._record == null || u._sent < u.photos.length)) {
      final ids = <int>[];
      // It may grow meanwhile.
      for (var i = u._sent; i < u.photos.length; i++) {
        ids.add(await u.photos[i].upload(_api));
        if (!_all.contains(u)) return;
      }
      if (u._record case final record?) {
        // All of a record's photos are replaced, so any others there now are sent too.
        final now = await _api.record(record);
        await _api.setPhotos(record, {...now.photos, ...ids}.toList());
      } else {
        u._record = await _api.create(u.fields!, photos: ids);
      }
      u._sent += ids.length;
      await refresh?.call();
    }
    if (_all.remove(u)) u._done.complete(u._record);
  }

  void _changed() {
    if (_disposed) return;
    warnOnLeaving(this, _all.isNotEmpty);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    warnOnLeaving(this, false);
    super.dispose();
  }
}
