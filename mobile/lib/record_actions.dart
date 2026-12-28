import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'app_router.dart';
import 'capture_page.dart';
import 'edit_page.dart';
import 'inventory.dart';
import 'label_pick.dart';
import 'move_page.dart';
import 'new_photo.dart';
import 'place.dart';
import 'platform.dart';
import 'recents.dart';
import 'record_details.dart';
import 'record_store.dart';
import 'settings.dart';
import 'trials.dart';
import 'uploads.dart';

/// Changes records on behalf of the page at [context].
class RecordActions {
  RecordActions(
    this.context, {
    required this.store,
    required this.router,
    required this.settings,
    required this.find,
    required this.scan,
  });

  final BuildContext context;
  final RecordStore store;
  final AppRouter router;
  final Settings Function() settings;

  /// Looks for a record with the camera.
  final void Function(Record) find;

  /// Picks a label with the camera.
  final Future<T?> Function<T>(LabelPick) scan;

  /// Photos searched by, under the name the link gives them.
  final searchPhotos = <String, Uint8List>{};

  Api get _api => store.api;
  Inventory get _inventory => store.inventory!;

  int get _here => resolvePlace(router.query, _inventory).id;

  void run(RecordAction action, Record record) => switch (action) {
    RecordAction.find => find(record),
    RecordAction.edit => edit(record),
    RecordAction.move => move(record),
    RecordAction.moveHere => moveInto(record, _here),
    RecordAction.addPhoto => addPhoto(record),
    RecordAction.addInside => add(record.id),
    RecordAction.photoInside => addFromPhoto(record.id),
    RecordAction.similar => router.open({..._where, 'like': '${record.id}'}),
    RecordAction.delete => delete(record),
  };

  Future<void> add(int parent, {List<NewPhoto> photos = const []}) async {
    final item = await _push<NewItem>(
      EditPage(
        store: store,
        parentId: parent,
        photos: photos,
        scan: _scanNumber(null),
      ),
    );
    if (item != null && context.mounted) await _sendItem(parent, item);
  }

  /// Edits a new item that failed, before trying again.
  Future<void> fix(Upload upload) async {
    final parent = upload.fields!.parentId ?? 0;
    final item = await _push<NewItem>(
      EditPage(
        store: store,
        parentId: parent,
        photos: upload.photos,
        replacing: upload,
        scan: _scanNumber(null),
      ),
    );
    if (item == null || !context.mounted) return;
    store.uploads.discard(upload);
    await _sendItem(parent, item);
  }

  /// Shows a new item where it is going, and picks it out once there if nothing else has been
  /// done since.
  Future<void> _sendItem(int parent, NewItem item) async {
    final upload = store.uploads.add(item.fields, item.photos);
    final here = {if (parent != 0) 'r': '$parent'};
    if (parent != _here || _searching) {
      router.open(here);
    }
    final since = router.query;
    final id = await upload.done;
    if (_showing && store.uploads.isEmpty && mapEquals(router.query, since)) {
      router.replace({...here, 'i': '$id'});
    }
  }

  bool get _searching =>
      const ['q', 'like', 'photo'].any(router.query.containsKey);

  /// Whether nothing covers the page.
  bool get _showing =>
      context.mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> edit(Record record) {
    // Search results may be older.
    final now = _inventory[record.id] ?? record;
    return _push<void>(
      EditPage(store: store, record: now, scan: _scanNumber(now)),
    );
  }

  Future<String?> Function()? _scanNumber(Record? record) =>
      canFindByCamera ? () => scan(LabelPick.number(record)) : null;

  /// Makes records of just photos, to be described later or by the AI.
  Future<void> addFromPhoto(int parent) async {
    if (hasPhotoCamera && await askForCamera()) {
      if (!context.mounted) return;
      final items = <Upload>[];
      final elsewhere = await _push<bool>(
        CapturePage(
          settings: settings(),
          store: store,
          parent: parent,
          place: _nameOf(parent),
          onItem: items.add,
        ),
      );
      if (elsewhere != true) {
        if (items.isNotEmpty) await _sayAdded(parent, items);
        return;
      }
    }
    if (!context.mounted) return;
    final photo = await _photo(() => takePhoto(context));
    if (photo == null) return;
    await _sayAdded(parent, [
      store.uploads.add(RecordFields(parentId: parent), [photo]),
    ]);
  }

  /// Once they are all there.
  Future<void> _sayAdded(int parent, List<Upload> items) async {
    final ids = await Future.wait(items.map((u) => u.done));
    if (!_showing) return;
    final added = ids.length > 1 ? null : store.inventory?[ids.single];
    _say(
      '${ids.length == 1 ? 'Added' : 'Added ${ids.length} items'} to '
      '${_nameOf(parent)}',
      action: added == null ? null : ('Edit', () => edit(added)),
    );
  }

  /// Adds a photo to a new item on its way to the server, or that got there meanwhile.
  Future<void> addPhotoTo(Upload upload) async {
    final photo = await _photo(
      canTakePhoto ? () => takePhoto(context) : choosePhoto,
    );
    if (photo == null || store.uploads.addTo(upload, [photo])) return;
    if (store.inventory?[upload.record ?? 0] case final record?) {
      await addPhotos(record, [photo]);
    }
  }

  /// What can be done about an upload that failed.
  Future<void> showFailed(Upload upload) async {
    final what = await showModalBottomSheet<VoidCallback>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        Widget choice(IconData icon, String text, VoidCallback run) => ListTile(
          leading: Icon(icon),
          title: Text(text),
          onTap: () => Navigator.pop(context, run),
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(title: Text(failure(upload))),
                choice(Icons.refresh, 'Retry', store.uploads.retry),
                if (upload.fields != null && upload.record == null)
                  choice(Icons.edit_outlined, 'Edit', () => fix(upload)),
                choice(Icons.delete_outline, 'Discard', () => _discard(upload)),
              ],
            ),
          ),
        );
      },
    );
    if (context.mounted) what?.call();
  }

  static String failure(Upload upload) =>
      'Couldn’t add ${switch (upload) {
        Upload(fields: null, :final name) => 'photos to $name',
        Upload(name: '') => 'the photo',
        Upload(:final name) => name,
      }}: ${upload.error}';

  Future<void> _discard(Upload upload) async {
    if (await _sure(
      'Discard it?',
      'The server doesn’t have all of it, so what is missing would be lost.',
      'Discard',
    )) {
      store.uploads.discard(upload);
    }
  }

  /// Whether signing out is fine, though it loses what is still on its way.
  Future<bool> canSignOut() async {
    if (store.uploads.isEmpty) return true;
    final sure = await _sure(
      'Sign out now?',
      'What is still uploading would be lost.',
      'Sign out',
    );
    if (sure) store.uploads.clear();
    return sure;
  }

  Future<bool> _sure(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> addPhoto(Record record) async {
    final photo = await _photo(() => takePhoto(context));
    if (photo != null) await addPhotos(record, [photo]);
  }

  Future<void> addPhotos(Record record, List<NewPhoto> photos) async {
    final upload = store.uploads.addPhotos(record, photos);
    if (upload == null) return;
    await upload.done;
    final count = upload.photos.length;
    if (_showing) {
      _say(
        '${count == 1 ? 'Photo' : '$count photos'} added to '
        '${_nameOf(record.id)}',
      );
    }
  }

  Future<void> move(Record record) async {
    final now = _inventory[record.id] ?? record;
    final to = await _push<int>(
      MovePage(
        record: now,
        inventory: _inventory,
        scan: canFindByCamera ? () => scan(LabelPick.home(now)) : null,
      ),
    );
    if (to == null) return;
    rememberHome(to);
    await moveInto(now, to);
  }

  /// 0 is the top level.
  Future<void> moveInto(Record record, int to) =>
      _move(record, to, undo: (_inventory[record.id] ?? record).parentId ?? 0);

  Future<void> _move(Record record, int to, {int? undo}) =>
      _attempt('move ${record.name}', () async {
        await _api.move(record.id, to);
        await store.reload();
        _say(
          'Moved ${record.name} to ${_nameOf(to)}',
          action: undo == null ? null : ('Undo', () => _move(record, undo)),
          // Where there may be more to move.
          also: undo == null || (undo == _here && !_searching)
              ? null
              : (
                  'Back to ${_nameOf(undo)}',
                  () => router.open({if (undo != 0) 'r': '$undo'}),
                ),
        );
      });

  Future<void> delete(Record record) async {
    final now = _inventory[record.id] ?? record;
    final inside = _inventory.childrenOf(now.id).length;
    final parent = now.parentId ?? 0;
    final sure = await _sure(
      'Delete ${now.name}?',
      [
        'This can’t be undone.',
        if (now.photos.isNotEmpty) 'Its photos are deleted too.',
        if (inside > 0) 'What is inside moves to ${_nameOf(parent)}.',
      ].join(' '),
      'Delete',
    );
    if (!sure || !context.mounted) return;
    await _attempt('delete ${now.name}', () async {
      final inIt = _here == now.id;
      await _api.delete(now.id);
      // Before reloading, or the link would lead nowhere.
      if (inIt || router.query['i'] == '${now.id}') {
        router.replace(parent == 0 ? const {} : {'r': '$parent'});
      }
      await store.reload();
      _say('Deleted ${now.name}');
    });
  }

  Future<void> searchByPhoto() async {
    final take = canTakePhoto
        ? await showModalBottomSheet<bool>(
            context: context,
            showDragHandle: true,
            builder: (context) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.photo_camera_outlined),
                    title: const Text('Take photo'),
                    onTap: () => Navigator.pop(context, true),
                  ),
                  ListTile(
                    leading: const Icon(Icons.photo_library_outlined),
                    title: const Text('Choose photo'),
                    onTap: () => Navigator.pop(context, false),
                  ),
                ],
              ),
            ),
          )
        : false;
    if (take == null) return;
    final photo = await _photo(take ? () => takePhoto(context) : choosePhoto);
    if (photo == null) return;
    await _attempt('read the photo', () async {
      final small = await shrinkForSearch(photo.bytes);
      final name = '${DateTime.now().millisecondsSinceEpoch}';
      searchPhotos[name] = small;
      router.open({..._where, 'photo': name});
    });
  }

  /// Offers to add photos that were taken as Android closed the app.
  Future<void> recoverPhotos() async {
    final photos = await lostPhotos();
    if (photos.isEmpty) return;
    await store.reload();
    if (context.mounted && store.inventory != null) {
      await add(_here, photos: photos);
    }
  }

  Query get _where => {if (_here != 0) 'r': '$_here'};

  String _nameOf(int id) => id == 0 ? 'World' : _inventory[id]?.name ?? '#$id';

  Future<T?> _push<T>(Widget page) =>
      Navigator.push<T>(context, MaterialPageRoute(builder: (_) => page));

  Future<NewPhoto?> _photo(Future<NewPhoto?> Function() get) async {
    try {
      final photo = await get();
      return context.mounted ? photo : null;
    } catch (e) {
      _say('Couldn’t get a photo: $e');
      return null;
    }
  }

  /// Keeps offering another try, so that a failure doesn't lose a photo.
  Future<void> _attempt(String what, Future<void> Function() job) async {
    try {
      await job();
    } on UnauthorizedException {
      // The sign-in page takes over.
    } catch (e) {
      _say(
        'Couldn’t $what: $e',
        action: ('Retry', () => _attempt(what, job)),
        stay: true,
      );
    }
  }

  void _say(
    String text, {
    (String, VoidCallback)? action,
    (String, VoidCallback)? also,
    bool stay = false,
  }) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: switch (also) {
            (final label, final onPressed) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(
                      context,
                    ).colorScheme.inversePrimary,
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: () {
                    messenger.hideCurrentSnackBar();
                    onPressed();
                  },
                  icon: const Icon(Icons.arrow_back),
                  label: Text(label),
                ),
              ],
            ),
            null => Text(text),
          },
          duration: Duration(seconds: also == null ? 4 : 8),
          persist: stay,
          action: switch (action) {
            (final label, final onPressed) => SnackBarAction(
              label: label,
              onPressed: onPressed,
            ),
            null => null,
          },
        ),
      );
  }
}
