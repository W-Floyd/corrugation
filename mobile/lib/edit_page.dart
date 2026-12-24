import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'platform.dart';
import 'record_card.dart';
import 'record_store.dart';
import 'suggestions.dart';

/// Edits a record, or writes a new one. Pops with its ID once saved.
class EditPage extends StatefulWidget {
  const EditPage({
    super.key,
    required this.store,
    this.record,
    this.parentId = 0,
    this.photos = const [],
  });

  final RecordStore store;

  /// Null to add one, to [parentId], starting with [photos].
  final Record? record;
  final int parentId;
  final List<NewPhoto> photos;

  @override
  State<EditPage> createState() => _EditPageState();
}

class _EditPageState extends State<EditPage> {
  late final _record = widget.record;
  late final _before = _record == null
      ? RecordFields(parentId: widget.parentId)
      : RecordFields.of(_record);

  late final _title = TextEditingController(text: _before.title);
  late final _ref = TextEditingController(text: _before.ref);
  late final _quantity = TextEditingController(
    text: _before.quantity?.toString() ?? '',
  );
  late final _description = TextEditingController(text: _before.description);
  late bool _unsuggested = _before.unsuggested;

  late final List<int> _photos = [...?_record?.photos];
  final _removed = <int>{};
  late final List<NewPhoto> _added = [...widget.photos];

  int? _nextRef;
  bool _saving = false;
  String? _error;

  bool _suggesting = false;
  String? _suggestError;
  Suggestion? _suggestion;

  /// The saved photo whose suggestion the server is still working on.
  int? _awaited;
  late final StreamSubscription<String> _events;

  Api get _api => widget.store.api;

  RecordFields get _fields => RecordFields(
    title: _title.text,
    ref: _ref.text,
    description: _description.text,
    quantity: int.tryParse(_quantity.text),
    parentId: _before.parentId,
    unsuggested: _unsuggested,
  );

  bool get _changed =>
      _fields != _before || _added.isNotEmpty || _removed.isNotEmpty;

  bool get _refTaken =>
      widget.store.inventory?.refTaken(_ref.text, except: _record?.id) ?? false;

  @override
  void initState() {
    super.initState();
    for (final text in [_title, _ref, _quantity, _description]) {
      text.addListener(_update);
    }
    widget.store.addListener(_update);
    _events = widget.store.events.listen((message) {
      final photo = suggestionFor(message);
      if (photo != null && photo == _awaited) _suggest();
    });
    _loadNextRef();
  }

  @override
  void dispose() {
    warnOnLeaving(false);
    _events.cancel();
    widget.store.removeListener(_update);
    for (final text in [_title, _ref, _quantity, _description]) {
      text.dispose();
    }
    super.dispose();
  }

  void _update() => setState(() {});

  Future<void> _loadNextRef() async {
    try {
      final next = await _api.nextRef(excluding: _record?.id);
      if (mounted) setState(() => _nextRef = next);
    } catch (_) {
      // Only a hint.
    }
  }

  Future<void> _addPhotos(Future<List<NewPhoto>> Function() get) async {
    try {
      final photos = await get();
      if (mounted) setState(() => _added.addAll(photos));
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn’t get a photo: $e');
    }
  }

  Future<void> _suggest() async {
    if (_suggesting) return;
    setState(() {
      _suggesting = true;
      _suggestError = null;
    });
    final saved = _photos.where((id) => !_removed.contains(id)).firstOrNull;
    // Set first, so that news arriving during the request isn't missed.
    _awaited = saved;
    try {
      final Suggestion? found;
      if (saved != null) {
        found = await _api.suggestion(saved);
      } else {
        final photo = _added.first;
        found = await _api.suggest(photo.bytes, photo.name, type: photo.type);
      }
      if (!mounted) return;
      if (found != null) _fillBlanks(found);
    } catch (e) {
      _awaited = null;
      _suggestError = 'No suggestion: $e';
    }
    if (mounted) setState(() => _suggesting = false);
  }

  void _fillBlanks(Suggestion s) {
    _awaited = null;
    _suggestion = s;
    if (_title.text.trim().isEmpty) _title.text = s.title;
    if (_description.text.trim().isEmpty) _description.text = s.description;
    if (_quantity.text.isEmpty) _quantity.text = '${s.quantity ?? ''}';
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final added = [for (final p in _added) await p.upload(_api)];
      final int id;
      if (_record == null) {
        id = await _api.create(_fields, photos: added);
      } else {
        id = _record.id;
        final now = widget.store.inventory?[id] ?? _record;
        final was = RecordFields.of(now);
        final fields = _fields.onto(was, since: _before);
        if (fields != was) await _api.update(id, fields);
        if (added.isNotEmpty) {
          await _api.setPhotos(id, [
            ...{...now.photos, ...added}.difference(_removed),
          ]);
        }
        // Last, as it can't be undone.
        for (final photo in _removed) {
          await _api.deletePhoto(photo);
        }
      }
      await widget.store.reload();
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Couldn’t save: $e';
      });
    }
  }

  Future<void> _onBack() async {
    if (_saving) return;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard your changes?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  static final _number = RegExp(r'^\d+$');

  /// Something odd about the name, for boxes named by their number.
  String? get _nameWarning {
    final name = _title.text.trim();
    final ref = _ref.text.trim();
    if (!_number.hasMatch(name)) return null;
    if (_number.hasMatch(ref) && name != ref) {
      return 'Differs from the reference number';
    }
    if (_record != null && name != '${_record.id}') {
      return 'Differs from its ID, ${_record.id}';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    warnOnLeaving(_changed);
    final inventory = widget.store.inventory;
    final parent = inventory?[_before.parentId ?? 0];
    final hasPhoto = _added.isNotEmpty || _photos.length > _removed.length;
    return PopScope(
      canPop: !_changed && !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _onBack();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_record == null ? 'New item' : 'Edit ${_record.name}'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _saving || _refTaken ? null : _save,
                child: Text(_saving ? 'Saving…' : 'Save'),
              ),
            ),
          ],
          bottom: _saving
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(4),
                  child: LinearProgressIndicator(),
                )
              : null,
        ),
        body: AbsorbPointer(
          absorbing: _saving,
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (_record == null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          'In ${pathOf([
                            if (parent != null) ...[...inventory!.containersOf(parent.id), parent],
                          ])}',
                        ),
                      ),
                    if (_photos.isNotEmpty || _added.isNotEmpty) _photoStrip(),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (canTakePhoto)
                          OutlinedButton.icon(
                            onPressed: () =>
                                _addPhotos(() async => [?await takePhoto()]),
                            icon: const Icon(Icons.photo_camera_outlined),
                            label: const Text('Take photo'),
                          ),
                        OutlinedButton.icon(
                          onPressed: () => _addPhotos(choosePhotos),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: const Text('Choose photos'),
                        ),
                        if (hasPhoto)
                          OutlinedButton.icon(
                            onPressed: _suggesting || _awaited != null
                                ? null
                                : _suggest,
                            icon: const Icon(Icons.auto_awesome_outlined),
                            label: const Text('Fill in with AI'),
                          ),
                      ],
                    ),
                    ..._suggestions(),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _title,
                      autofocus: _record == null && widget.photos.isEmpty,
                      textInputAction: TextInputAction.next,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        labelText: 'Name',
                        helperText: _nameWarning,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _ref,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: 'Reference number',
                        helperText: _record == null && _added.isNotEmpty
                            ? 'If blank, a code in the photos is used'
                            : null,
                        errorText: _refTaken ? 'Already in use' : null,
                        suffixIcon: _ref.text.isEmpty && _nextRef != null
                            ? TextButton(
                                onPressed: () => _ref.text = '$_nextRef',
                                child: Text('Use $_nextRef'),
                              )
                            : null,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _quantity,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(9),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'Quantity',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _description,
                      minLines: 3,
                      maxLines: null,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        labelText: 'Description',
                        alignLabelWithHint: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Include its AI suggestion in searches',
                      ),
                      value: !_unsuggested,
                      onChanged: (on) => setState(() => _unsuggested = !on),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _photoStrip() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: SizedBox(
      height: 140,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final id in _photos)
            _tile(
              Photo(_api, id),
              removed: _removed.contains(id),
              onToggle: () => setState(
                () => _removed.contains(id)
                    ? _removed.remove(id)
                    : _removed.add(id),
              ),
            ),
          for (final photo in _added)
            _tile(
              Image.memory(
                photo.bytes,
                fit: BoxFit.cover,
                cacheHeight: 420,
                errorBuilder: (_, _, _) =>
                    const Center(child: Icon(Icons.image_outlined)),
              ),
              onToggle: () => setState(() => _added.remove(photo)),
            ),
        ],
      ),
    ),
  );

  Widget _tile(
    Widget photo, {
    bool removed = false,
    required VoidCallback onToggle,
  }) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox.square(
        dimension: 140,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(opacity: removed ? 0.25 : 1, child: photo),
            Align(
              alignment: Alignment.topRight,
              child: IconButton.filledTonal(
                tooltip: removed ? 'Keep photo' : 'Remove photo',
                icon: Icon(removed ? Icons.undo : Icons.close),
                onPressed: onToggle,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _suggestions() {
    final s = _suggestion;
    Widget offer(String text, TextEditingController field) => ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: const Icon(Icons.auto_awesome_outlined),
      title: Text(text),
      trailing: TextButton(
        onPressed: () => field.text = text,
        child: const Text('Use'),
      ),
    );
    return [
      if (_suggesting || _awaited != null)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Looking at the photo. Blank fields fill in when done.'),
        ),
      if (_suggestError != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_suggestError!),
        ),
      // What didn't go into a blank.
      if (s != null)
        for (final (text, field) in [
          (s.title, _title),
          (s.description, _description),
          ('${s.quantity ?? ''}', _quantity),
        ])
          if (text.isNotEmpty && text != field.text) offer(text, field),
    ];
  }
}
