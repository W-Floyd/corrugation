import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'commands.dart';
import 'discard.dart';
import 'inventory.dart';
import 'label_list.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'photo_drop.dart';
import 'platform.dart';
import 'pulse.dart';
import 'record_card.dart';
import 'record_store.dart';
import 'suggestions.dart';
import 'uploads.dart';

/// Edits a record, or writes a new one. Pops with its ID once saved.
class EditPage extends StatefulWidget {
  const EditPage({
    super.key,
    required this.store,
    this.record,
    this.parentId = 0,
    this.photos = const [],
    this.scan,
    this.replacing,
  });

  final RecordStore store;

  /// Null to add one, to [parentId], starting with [photos]. That completes with a [NewItem]
  /// for the caller to send.
  final Record? record;
  final int parentId;
  final List<NewPhoto> photos;

  /// Reads a reference number off a label with the camera; null without one.
  final Future<String?> Function()? scan;

  /// The new item to start from, which failed as it was.
  final Upload? replacing;

  @override
  State<EditPage> createState() => _EditPageState();
}

typedef NewItem = ({RecordFields fields, List<NewPhoto> photos});

typedef _Change = ({String label, TextEditingController field, String text});

class _EditPageState extends State<EditPage> {
  late final _record = widget.record;
  late final _before = _record == null
      ? RecordFields(parentId: widget.parentId)
      : RecordFields.of(_record);

  late final _start = widget.replacing?.fields ?? _before;

  late final _title = TextEditingController(text: _start.title);
  late final _ref = TextEditingController(text: _start.ref);
  late final _quantity = TextEditingController(
    text: _start.quantity?.toString() ?? '',
  );
  late final _description = TextEditingController(text: _start.description);
  late bool _unsuggested = _before.unsuggested;

  late final List<int> _photos = [...?_record?.photos];
  final _removed = <int>{};
  late final List<NewPhoto> _added = [...widget.photos];

  late final _refFocus = FocusNode(onKeyEvent: _onRefKey);
  int? _nextRef;
  bool _saving = false;

  /// Photos are being held over the page.
  bool _dropping = false;
  String? _error;

  bool _suggesting = false;
  String? _suggestError;
  Suggestion? _suggestion;

  /// What the server gave up on, until told to try again.
  SuggestionSource? _gaveUp;

  /// What the server is still working on a suggestion from.
  SuggestionSource? _awaited;
  bool _fromContents = false;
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
      (widget.store.inventory?.refTaken(_ref.text, except: _record?.id) ??
          false) ||
      _pendingRefs.contains(_ref.text.trim());

  /// Those of new items the server doesn't know of yet.
  Iterable<String> get _pendingRefs =>
      widget.store.uploads.refs(except: widget.replacing);

  /// The next number, or the next after the prefix typed.
  String? get _readyRef => _ref.text.isEmpty
      ? _nextFree
      : nextWithPrefix(_ref.text, [
          ...?widget.store.inventory?.refs(except: _record?.id),
          ..._pendingRefs,
        ]);

  String? get _nextFree {
    var next = _nextRef;
    if (next == null) return null;
    final pending = _pendingRefs.toSet();
    while (pending.contains('$next') ||
        (pending.isNotEmpty &&
            widget.store.inventory!.refTaken('$next', except: _record?.id))) {
      next = next! + 1;
    }
    return '$next';
  }

  void _useRef(String ref) => _ref.value = TextEditingValue(
    text: ref,
    selection: TextSelection.collapsed(offset: ref.length),
  );

  Future<void> _scanRef() async {
    final ref = await widget.scan!();
    if (ref != null && mounted) _useRef(ref);
  }

  /// Tab completes a prefix. An empty field is only passed through, as it may be left blank.
  KeyEventResult _onRefKey(FocusNode _, KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.tab ||
        keys.isShiftPressed ||
        keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed ||
        _ref.text.isEmpty) {
      return KeyEventResult.ignored;
    }
    final ready = _readyRef;
    if (ready == null) return KeyEventResult.ignored;
    _useRef(ready);
    return KeyEventResult.handled;
  }

  bool get _canSave => !_saving && !_refTaken;

  @override
  void initState() {
    super.initState();
    for (final text in [_title, _ref, _quantity, _description]) {
      text.addListener(_update);
    }
    widget.store.addListener(_update);
    _events = widget.store.events.listen((message) {
      final source = suggestionFor(message);
      if (source != null && source == _awaited) {
        _suggest(contents: _fromContents);
      }
    });
    _loadNextRef();
  }

  @override
  void dispose() {
    warnOnLeaving(this, false);
    _events.cancel();
    widget.store.removeListener(_update);
    for (final text in [_title, _ref, _quantity, _description]) {
      text.dispose();
    }
    _refFocus.dispose();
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

  /// From the photos, or, for a name only, from the [contents].
  Future<void> _suggest({bool contents = false}) async {
    if (_suggesting) return;
    setState(() {
      _fromContents = contents;
      _suggesting = true;
      _suggestError = null;
      _suggestion = null;
    });
    final photo = _photos.where((id) => !_removed.contains(id)).firstOrNull;
    final saved = contents
        ? fromContents(_record!.id)
        : photo == null
        ? null
        : fromPhoto(photo);
    // Set first, so that news arriving during the request isn't missed.
    _awaited = saved;
    try {
      final Suggestion? found;
      if (saved != null) {
        if (_gaveUp == saved) await _api.retrySuggestion(saved);
        _gaveUp = null;
        final status = await _api.suggestion(saved);
        if (status.failed case final why?) {
          _gaveUp = saved;
          throw why;
        }
        // An older one would only be replaced.
        found = status.pending ? null : status.found;
        if (!status.pending) {
          _awaited = null;
          if (contents && found == null) throw 'nothing in it has a name';
        }
      } else {
        final photo = _added.first;
        found = await _api.suggest(photo.bytes, photo.name, type: photo.type);
      }
      if (!mounted) return;
      if (found != null) {
        _awaited = null;
        _suggestion = found;
      }
    } catch (e) {
      _awaited = null;
      _suggestError = 'No suggestion: $e';
    }
    if (mounted) setState(() => _suggesting = false);
  }

  /// What the suggestion would change.
  List<_Change> get _changes => [
    if (_suggestion case final s?)
      for (final c in [
        (label: 'Name', field: _title, text: s.title.trim()),
        (label: 'Quantity', field: _quantity, text: '${s.quantity ?? ''}'),
        (label: 'Description', field: _description, text: s.description.trim()),
      ])
        if (c.text.isNotEmpty && c.text != c.field.text.trim()) c,
  ];

  void _use(Iterable<_Change> changes) {
    for (final c in changes) {
      c.field.text = c.text;
    }
    if (_changes.isEmpty) setState(() => _suggestion = null);
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final record = _record;
    if (record == null) {
      return Navigator.pop<NewItem>(context, (fields: _fields, photos: _added));
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final added = [for (final p in _added) await p.upload(_api)];
      final id = record.id;
      final now = widget.store.inventory?[id] ?? record;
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
      await widget.store.reload();
      if (mounted) Navigator.pop(context);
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
    if (await confirmDiscard(context) && mounted) Navigator.pop(context);
  }

  /// Enter in a one-line field saves. A touch keyboard's goes to the next field instead.
  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.enter ||
        !hasKeyboard) {
      return KeyEventResult.ignored;
    }
    // Not on a button, nor where it starts a new line or accepts what an input method suggests.
    final text = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (text == null ||
        text.widget.maxLines != 1 ||
        text.textEditingValue.composing.isValid ||
        HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (_canSave) _save();
    return KeyEventResult.handled;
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
    warnOnLeaving(this, _changed);
    final inventory = widget.store.inventory;
    final parent = inventory?[_before.parentId ?? 0];
    final readyRef = _readyRef;
    final hasPhoto = _added.isNotEmpty || _photos.length > _removed.length;
    final holds =
        widget.store.inventory?.childrenOf(_record?.id ?? -1).isNotEmpty ??
        false;
    return PopScope(
      canPop: !_changed && !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _onBack();
      },
      child: SaveKeys(
        onSave: _canSave ? _save : null,
        child: Scaffold(
          appBar: AppBar(
            title: Text(_record == null ? 'New item' : 'Edit ${_record.name}'),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: FilledButton(
                  onPressed: _canSave ? _save : null,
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
          body: PhotoDrop(
            enabled: !_saving,
            onOver: (at) {
              if ((at != null) != _dropping) {
                setState(() => _dropping = at != null);
              }
            },
            onDrop: (photos, _) => setState(() => _added.addAll(photos)),
            child: DropHint(
              text: _dropping ? 'Add photos' : null,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _onKey,
                child: AbsorbPointer(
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
                            if (_photos.isNotEmpty || _added.isNotEmpty)
                              _photoStrip(),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (canTakePhoto)
                                  OutlinedButton.icon(
                                    onPressed: () => _addPhotos(
                                      () async => [?await takePhoto(context)],
                                    ),
                                    icon: const Icon(
                                      Icons.photo_camera_outlined,
                                    ),
                                    label: const Text('Take photo'),
                                  ),
                                OutlinedButton.icon(
                                  onPressed: () => _addPhotos(choosePhotos),
                                  icon: const Icon(
                                    Icons.photo_library_outlined,
                                  ),
                                  label: const Text('Choose photos'),
                                ),
                                if (hasPhoto)
                                  OutlinedButton.icon(
                                    onPressed: _suggesting || _awaited != null
                                        ? null
                                        : _suggest,
                                    icon: const Icon(
                                      Icons.auto_awesome_outlined,
                                    ),
                                    label: const Text('Suggest with AI'),
                                  ),
                                if (holds)
                                  OutlinedButton.icon(
                                    onPressed: _suggesting || _awaited != null
                                        ? null
                                        : () => _suggest(contents: true),
                                    icon: const Icon(
                                      Icons.auto_awesome_outlined,
                                    ),
                                    label: const Text('Name from contents'),
                                  ),
                              ],
                            ),
                            ..._suggestions(),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _title,
                              autofocus:
                                  hasKeyboard ||
                                  (_record == null && widget.photos.isEmpty),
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
                              focusNode: _refFocus,
                              autocorrect: false,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                labelText: 'Reference number',
                                helperText: _record == null && _added.isNotEmpty
                                    ? 'If blank, a code in the photos is used'
                                    : null,
                                errorText: _refTaken ? 'Already in use' : null,
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (readyRef != null)
                                      TextButton(
                                        onPressed: () => _useRef(readyRef),
                                        child: Text('Use $readyRef'),
                                      ),
                                    if (widget.scan != null)
                                      IconButton(
                                        tooltip: 'Scan label',
                                        icon: const Icon(Icons.qr_code_scanner),
                                        onPressed: _scanRef,
                                      ),
                                  ],
                                ),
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
                              onChanged: (on) =>
                                  setState(() => _unsuggested = !on),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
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

  List<Widget> _suggestions() => [
    if (_suggesting || _awaited != null)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Pulse(
          child: Text(
            'Looking at ${_fromContents ? 'what is in it' : 'the photo'}. '
            'You can review what it suggests.',
          ),
        ),
      ),
    if (_suggestError != null)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_suggestError!),
      ),
    if (_suggestion != null) _review(),
  ];

  Widget _review() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final changes = _changes;
    return Card.outlined(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              changes.isEmpty ? 'The AI suggests no changes' : 'AI suggestions',
              style: theme.textTheme.titleSmall,
            ),
            for (final c in changes)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.label,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: muted,
                            ),
                          ),
                          for (final (side, text) in [
                            ('Before', c.field.text.trim()),
                            ('After', c.text),
                          ])
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 56,
                                    child: Text(
                                      side,
                                      style: TextStyle(color: muted),
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      text.isEmpty ? 'Blank' : text,
                                      style: text.isEmpty
                                          ? TextStyle(
                                              color: muted,
                                              fontStyle: FontStyle.italic,
                                            )
                                          : null,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => _use([c]),
                      child: const Text('Use'),
                    ),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                children: [
                  TextButton(
                    onPressed: () => setState(() => _suggestion = null),
                    child: const Text('Dismiss'),
                  ),
                  if (changes.length > 1)
                    TextButton(
                      onPressed: () => _use(changes),
                      child: const Text('Use all'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
