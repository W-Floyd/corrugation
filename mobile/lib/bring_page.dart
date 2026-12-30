import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'commands.dart';
import 'inventory.dart';
import 'label_link.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'record_card.dart';
import 'record_store.dart';

/// Moves things from anywhere into one container, one after another, each as soon as it is picked.
class BringPage extends StatefulWidget {
  const BringPage({
    super.key,
    required this.store,
    required this.here,
    required this.nameOf,
    required this.names,
    this.scan,
  });

  final RecordStore store;

  /// The container's ID.
  final int here;

  /// A record's display name, and what tells when any has changed.
  final String Function(Record) nameOf;
  final Listenable names;

  /// Picks what to move by its label; null without a camera.
  final Future<int?> Function()? scan;

  @override
  State<BringPage> createState() => _BringPageState();
}

class _BringPageState extends State<BringPage> {
  final _query = TextEditingController();
  final _focus = FocusNode();

  Timer? _debounce;

  /// What to find things like, instead of a query.
  Uint8List? _photo;

  /// What the server found beyond the text matches.
  List<int> _smart = const [];
  bool _searching = false;
  bool _smartFailed = false;

  /// Where each thing moved came from, the last one last.
  final _from = <int, int>{};
  final _moving = <int>{};

  RecordStore get _store => widget.store;
  Inventory? get _inventory => _store.inventory;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onQuery(String text) {
    _debounce?.cancel();
    final query = text.trim();
    setState(() {
      _photo = null;
      _smart = const [];
      _smartFailed = false;
      _searching = query.isNotEmpty;
    });
    if (query.isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      List<int>? hits;
      try {
        hits = [for (final r in (await _store.api.search(query)).records) r.id];
      } catch (_) {
        // Text matches still work without the server.
      }
      if (!mounted || _query.text.trim() != query) return;
      setState(() {
        _searching = false;
        _smartFailed = hits == null;
        _smart = hits ?? const [];
      });
    });
  }

  Future<void> _searchByPhoto() async {
    _focus.unfocus();
    Uint8List? photo;
    try {
      final taken = await takeOrChoosePhoto(context);
      if (taken == null) return;
      final small = await shrinkForSearch(taken.bytes);
      if (!mounted) return;
      _query.clear();
      _onQuery('');
      setState(() {
        _photo = photo = small;
        _searching = true;
      });
      final found = await _store.api.searchByPhoto(small);
      if (!mounted || _photo != small) return;
      setState(() {
        _searching = false;
        _smart = [for (final r in found.records) r.id];
      });
    } catch (e) {
      // Something else is being searched for by now.
      if (!mounted || (photo != null && _photo != photo)) return;
      if (photo != null) _onQuery('');
      _say('Couldn’t search by photo: $e');
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// What was moved, or, when searching, an exact number first.
  List<Record> _records(Inventory inventory) {
    final query = _query.text.trim();
    if (query.isEmpty && _photo == null) {
      return [for (final id in _from.keys.toList().reversed) ?inventory[id]];
    }
    final ids = {
      if (query.isNotEmpty)
        ?inventory.resolve(LabelLink.ref(normalizeRef(query)))?.id,
      for (final r in inventory.search(query)) r.id,
      ..._smart,
    }..remove(widget.here);
    return [for (final id in ids) ?inventory[id]];
  }

  Future<void> _move(Record r, int to) async {
    if (!_moving.add(r.id)) return;
    setState(() {});
    final from = _inventory![r.id]?.parentId ?? 0;
    try {
      await _store.api.move(r.id, to);
      _from.remove(r.id);
      if (to == widget.here) _from[r.id] = from;
      await _store.reload();
    } catch (e) {
      if (mounted) _say('Couldn’t move ${widget.nameOf(r)}: $e');
    }
    if (!mounted) return;
    setState(() => _moving.remove(r.id));
  }

  void _bring(Record r) {
    // What is typed next is about the next thing.
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
    _move(r, widget.here);
  }

  Future<void> _scan() async {
    _focus.unfocus();
    final id = await widget.scan!();
    if (!mounted) return;
    if (_inventory?[id ?? 0] case final record?) {
      _query.clear();
      _onQuery('');
      _bring(record);
    }
  }

  void _onSubmitted(String _) {
    // On a touch keyboard, this key only means to be done typing.
    if (!hasKeyboard) return;
    final first = _inventory == null
        ? null
        : _records(
            _inventory!,
          ).where((r) => _inventory!.canHold(widget.here, r)).firstOrNull;
    if (first != null && _query.text.trim().isNotEmpty) _bring(first);
    // After the field has let go of the focus, as it does for this key.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_store, widget.names]),
    builder: (context, _) {
      final inventory = _inventory;
      final here = inventory?[widget.here];
      return Scaffold(
        appBar: AppBar(
          title: Text(
            'Move items to ${here == null ? 'here' : widget.nameOf(here)}',
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: SearchBar(
                  controller: _query,
                  focusNode: _focus,
                  autoFocus: true,
                  hintText: _photo == null
                      ? 'Search everywhere'
                      : 'What looks like this',
                  leading: switch (_photo) {
                    final photo? => ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        photo,
                        width: 40,
                        height: 40,
                        fit: BoxFit.cover,
                        semanticLabel: 'The photo searched by',
                      ),
                    ),
                    null => const Icon(Icons.search),
                  },
                  textInputAction: TextInputAction.search,
                  onChanged: _onQuery,
                  onSubmitted: _onSubmitted,
                  // Picking one shouldn't end the typing.
                  onTapOutside: (_) {},
                  trailing: [
                    if (_query.text.isNotEmpty || _photo != null)
                      IconButton(
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _query.clear();
                          _onQuery('');
                          _focus.requestFocus();
                        },
                      ),
                    IconButton(
                      tooltip: 'Search by photo',
                      icon: const Icon(Icons.image_search),
                      onPressed: _searchByPhoto,
                    ),
                    if (widget.scan != null)
                      IconButton(
                        tooltip: 'Scan its label',
                        icon: const Icon(Icons.qr_code_scanner),
                        onPressed: _scan,
                      ),
                  ],
                ),
              ),
              Expanded(
                child: inventory == null || here == null
                    ? const Center(child: Text('It is no longer there'))
                    : _list(inventory),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _list(Inventory inventory) {
    final records = _records(inventory);
    final blank = _query.text.trim().isEmpty && _photo == null;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (blank && records.isEmpty)
          const ListTile(
            title: Text('Find something, then tap it to move it here.'),
          )
        else if (blank)
          const ListTile(dense: true, title: Text('Moved just now')),
        for (final r in records) _row(inventory, r),
        if (_searching)
          const LinearProgressIndicator()
        else if (_smartFailed)
          const ListTile(title: Text('Smart search unavailable'))
        else if (!blank && records.isEmpty)
          const ListTile(title: Text('No matches')),
      ],
    );
  }

  Widget _row(Inventory inventory, Record r) {
    final movable = inventory.canHold(widget.here, r);
    final isHere = r.parentId == widget.here;
    final from = isHere ? _from[r.id] : null;
    final facts = recordFacts(r);
    return ListTile(
      key: ValueKey(r.id),
      enabled: movable || isHere,
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox.square(
          dimension: 56,
          child: r.photos.isEmpty
              ? Icon(
                  inventory.childrenOf(r.id).isEmpty
                      ? Icons.label_outline
                      : Icons.inventory_2_outlined,
                )
              : Photo(_store.api, r.photos.first),
        ),
      ),
      title: Text(
        [widget.nameOf(r), facts].where((s) => s.isNotEmpty).join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        isHere
            ? (from == null ? 'Here already' : 'Moved here')
            : movable
            ? 'In ${pathOf(inventory.containersOf(r.id))}'
            : '${widget.nameOf(inventory[widget.here]!)} is inside it',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _moving.contains(r.id)
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : from != null
          ? TextButton(
              onPressed: () => _move(r, from),
              child: const Text('Undo'),
            )
          : movable
          ? const Icon(Icons.move_to_inbox)
          : null,
      onTap: movable && !_moving.contains(r.id) ? () => _bring(r) : null,
    );
  }
}
