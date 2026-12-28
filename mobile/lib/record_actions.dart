import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'app_router.dart';
import 'edit_page.dart';
import 'inventory.dart';
import 'label_pick.dart';
import 'move_page.dart';
import 'new_photo.dart';
import 'place.dart';
import 'recent_homes.dart';
import 'record_details.dart';
import 'record_store.dart';
import 'trials.dart';

/// Changes records on behalf of the page at [context].
class RecordActions {
  RecordActions(
    this.context, {
    required this.store,
    required this.router,
    required this.find,
    required this.scan,
  });

  final BuildContext context;
  final RecordStore store;
  final AppRouter router;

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
    final id = await _push<int>(
      EditPage(
        store: store,
        parentId: parent,
        photos: photos,
        scan: _scanNumber(null),
      ),
    );
    if (id == null || !context.mounted) return;
    final query = {if (parent != 0) 'r': '$parent', 'i': '$id'};
    parent == _here && !router.query.containsKey('q')
        ? router.replace(query)
        : router.open(query);
  }

  Future<void> edit(Record record) {
    // Search results may be older.
    final now = _inventory[record.id] ?? record;
    return _push<int>(
      EditPage(store: store, record: now, scan: _scanNumber(now)),
    );
  }

  Future<String?> Function()? _scanNumber(Record? record) =>
      canFindByCamera ? () => scan(LabelPick.number(record)) : null;

  /// Makes a record of just a photo, to be described later or by the AI.
  Future<void> addFromPhoto(int parent) async {
    final photo = await _photo(() => takePhoto(context));
    if (photo == null) return;
    await _attempt('add the photo', () async {
      final id = await _api.create(
        RecordFields(parentId: parent),
        photos: [await photo.upload(_api)],
      );
      await store.reload();
      final added = store.inventory?[id];
      _say(
        'Added to ${_nameOf(parent)}',
        action: added == null ? null : ('Edit', () => edit(added)),
      );
    });
  }

  Future<void> addPhoto(Record record) async {
    final photo = await _photo(() => takePhoto(context));
    if (photo != null) await addPhotos(record, [photo]);
  }

  Future<void> addPhotos(Record record, List<NewPhoto> photos) {
    final what = photos.length == 1 ? 'photo' : '${photos.length} photos';
    return _attempt('add the $what', () async {
      final ids = [for (final p in photos) await p.upload(_api)];
      final now = _inventory[record.id] ?? record;
      await _api.setPhotos(record.id, {...now.photos, ...ids}.toList());
      await store.reload();
      _say('${photos.length == 1 ? 'Photo' : what} added to ${now.name}');
    });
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
        );
      });

  Future<void> delete(Record record) async {
    final now = _inventory[record.id] ?? record;
    final inside = _inventory.childrenOf(now.id).length;
    final parent = now.parentId ?? 0;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${now.name}?'),
        content: Text(
          [
            'This can’t be undone.',
            if (now.photos.isNotEmpty) 'Its photos are deleted too.',
            if (inside > 0) 'What is inside moves to ${_nameOf(parent)}.',
          ].join(' '),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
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

  void _say(String text, {(String, VoidCallback)? action, bool stay = false}) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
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
