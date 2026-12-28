import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'platform.dart';
import 'upload_files.dart';

/// A new item, or more photos for one the server has, on its way there.
class Upload {
  Upload._(this._id, this._fields, this._record, this._name, this.photos);

  /// What its files are named after. Later ones sort after earlier ones.
  final String _id;

  RecordFields? _fields;
  String _name;

  /// What the new item is to say; null if only photos are being added.
  RecordFields? get fields => _fields;

  /// What to call it. Blank for an item that is only photos.
  String get name => _name;

  /// More can be added until it is done.
  final List<NewPhoto> photos;

  /// How many of [photos] the server has put on the record.
  int _sent = 0;
  int? _record;
  String? _error;
  bool _held = false;
  final _done = Completer<int>();

  /// How many of [photos] have been written to files.
  int _kept = 0;

  /// The record's ID, once it has one.
  int? get record => _record;

  /// Why it failed. It stays until retried or discarded.
  String? get error => _error;

  /// Whether it waits to be released, as there is more to come.
  bool get held => _held;

  /// Completes with the record's ID; never, if discarded.
  Future<int> get done => _done.future;

  static String _nameFor(RecordFields fields) {
    final title = fields.title.trim();
    return title.isEmpty ? fields.ref.trim() : title;
  }

  String get _file => '$_id.json';
  String _photoFile(int i) => '$_id-$i';

  Map<String, Object?> _toJson() => {
    'fields': ?_fields?.toJson(),
    'record': _record,
    'name': _name,
    'sent': _sent,
    'photos': [
      for (final p in photos.take(_kept))
        {'name': p.name, 'type': p.type, 'uploaded': p.uploaded},
    ],
  };
}

/// Sends new items and photos one at a time, so that nobody has to wait for them.
class Uploads extends ChangeNotifier {
  Uploads(this._api, {UploadFiles? files}) : _files = files {
    if (files != null) _queue(() => _restore(files));
    _restored = _filing;
  }

  final Api _api;

  /// Null where they are lost if the app is closed.
  final UploadFiles? _files;

  /// The last change to files asked for; they are made in turn.
  Future<void> _filing = Future.value();
  late final Future<void> _restored;
  int _lastId = 0;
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

  /// If [held], it isn't sent until [release]d.
  Upload add(RecordFields fields, List<NewPhoto> photos, {bool held = false}) =>
      _add(
        Upload._(_newId(), fields, null, Upload._nameFor(fields), [...photos])
          .._held = held,
      );

  void release(Upload upload) {
    if (!upload._held) return;
    upload._held = false;
    _changed();
    start();
  }

  /// Gives a [held] item another reference number.
  void number(Upload upload, String ref) {
    assert(upload._held);
    final fields = upload._fields = upload._fields!.withRef(ref);
    upload._name = Upload._nameFor(fields);
    _keep(upload);
    _changed();
  }

  /// Takes the last photo off a [held] item, which is discarded if it has no other.
  void dropPhoto(Upload upload) {
    assert(upload._held);
    if (upload.photos.length < 2) return discard(upload);
    upload.photos.removeLast();
    // Its file is written over by the next, or goes with the rest.
    if (upload._kept > upload.photos.length) {
      upload._kept = upload.photos.length;
    }
    _keep(upload);
    _changed();
  }

  /// Null if they joined others already on their way to it.
  Upload? addPhotos(Record record, List<NewPhoto> photos) {
    final now = _all.where((u) => u._record == record.id).firstOrNull;
    if (now == null) {
      return _add(
        Upload._(_newId(), null, record.id, record.name, [...photos]),
      );
    }
    addTo(now, photos);
    return null;
  }

  /// False if it is no longer on its way.
  bool addTo(Upload upload, List<NewPhoto> photos) {
    if (!_all.contains(upload)) return false;
    upload.photos.addAll(photos);
    upload._error = null;
    _keep(upload);
    _changed();
    start();
    return true;
  }

  Upload _add(Upload upload) {
    _all.add(upload);
    _keep(upload);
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
    if (_all.remove(upload)) _forget(upload);
    _changed();
  }

  void clear() {
    _all.forEach(_forget);
    _all.clear();
    _changed();
  }

  /// Sends whatever hasn't failed or been held.
  Future<void> start() async {
    if (_running) return;
    _running = true;
    if (_files != null) await _restored;
    while (!_disposed) {
      final next = _all.where((u) => u._error == null && !u._held).firstOrNull;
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
        _keep(u);
      }
      if (u._record case final record?) {
        // All of a record's photos are replaced, so any others there now are sent too.
        final now = await _api.record(record);
        await _api.setPhotos(record, {...now.photos, ...ids}.toList());
      } else {
        u._record = await _api.create(u.fields!, photos: ids);
      }
      u._sent += ids.length;
      _keep(u);
      await refresh?.call();
    }
    if (_all.remove(u)) {
      _forget(u);
      u._done.complete(u._record);
    }
  }

  String _newId() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _lastId = now > _lastId ? now : _lastId + 1;
    return '$_lastId';
  }

  void _queue(Future<void> Function() change) =>
      _filing = _filing.then((_) => change()).catchError((Object e) {
        // They can still be sent, if the app stays open.
        debugPrint('Uploads are not kept: $e');
      });

  /// Writes down where [u] is at.
  void _keep(Upload u) {
    final files = _files;
    if (files == null) return;
    _queue(() async {
      // Photos first, so that what is written down is all there.
      while (_all.contains(u) && u._kept < u.photos.length) {
        final i = u._kept;
        final photo = u.photos[i];
        await files.write(u._photoFile(i), photo.bytes);
        // It may have been dropped, or replaced, meanwhile.
        if (i < u.photos.length && u.photos[i] == photo) u._kept = i + 1;
      }
      if (!_all.contains(u)) return;
      await files.write(u._file, utf8.encode(jsonEncode(u._toJson())));
    });
  }

  void _forget(Upload u) {
    final files = _files;
    if (files == null) return;
    _queue(() async {
      // First, as without it the photos are deleted by [_restore] at the latest.
      await files.delete(u._file);
      for (final name in await files.names()) {
        if (name.startsWith('${u._id}-')) await files.delete(name);
      }
    });
  }

  /// Takes up what was still to be sent when the app was closed.
  Future<void> _restore(UploadFiles files) async {
    final names = (await files.names())..sort();
    final found = <Upload>[];
    final known = <String>{};
    for (final name in names) {
      if (!name.endsWith('.json')) continue;
      final id = name.substring(0, name.length - '.json'.length);
      known.add(id);
      try {
        found.add(await _read(files, id));
      } catch (e) {
        debugPrint('Upload $id can’t be read: $e');
      }
    }
    for (final name in names) {
      if (!name.endsWith('.json') && !known.contains(name.split('-').first)) {
        await files.delete(name);
      }
    }
    if (found.isEmpty || _disposed) return;
    _all.insertAll(0, found);
    _changed();
  }

  Future<Upload> _read(UploadFiles files, String id) async {
    final json =
        jsonDecode(utf8.decode(await files.read('$id.json')))
            as Map<String, dynamic>;
    final photos = json['photos'] as List;
    final upload = Upload._(
      id,
      switch (json['fields']) {
        final Map<String, dynamic> fields => RecordFields.fromJson(fields),
        _ => null,
      },
      json['record'] as int?,
      json['name'] as String,
      [
        for (final (i, p) in photos.cast<Map<String, dynamic>>().indexed)
          NewPhoto(
            await files.read('$id-$i'),
            p['name'] as String,
            type: p['type'] as String?,
            uploaded: p['uploaded'] as int?,
          ),
      ],
    );
    return upload
      .._sent = json['sent'] as int
      .._kept = photos.length;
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
