import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'api.dart';
import 'camera_controls.dart';
import 'finder_overlay.dart';
import 'inventory.dart';
import 'label_camera.dart';
import 'label_link.dart';
import 'label_pick.dart';
import 'label_tracker.dart';
import 'look_alikes.dart';
import 'mover.dart';
import 'photo.dart';
import 'platform.dart';
import 'record_store.dart';
import 'settings.dart';
import 'suggestions.dart';

/// Live camera view that names labelled boxes and points out those holding the item searched for.
///
/// Pops with the query of the site page to open or, given something to pick a label for, with what
/// the one tapped gives.
class FinderPage extends StatefulWidget {
  const FinderPage({
    super.key,
    required this.settings,
    required this.store,
    this.target,
    this.pick,
    this.here,
  });

  final Settings settings;
  final RecordStore store;

  /// What to look for from the start.
  final Record? target;

  final LabelPick? pick;

  /// The container to offer moving things to.
  final Record? here;

  @override
  State<FinderPage> createState() => _FinderPageState();
}

class _FinderPageState extends State<FinderPage>
    with SingleTickerProviderStateMixin {
  final _camera = LabelCameraController();

  /// Null until the user has answered.
  bool? _cameraAllowed;
  String? _cameraError;
  final _tracker = LabelTracker();
  late final Ticker _ticker;
  final _elapsed = ValueNotifier(Duration.zero);
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  Size _view = Size.zero;

  Inventory? get _inventory => widget.store.inventory;

  late final _mover = switch (widget.here) {
    final here? => Mover(widget.store, here.id),
    null => null,
  };

  String get _here => switch (widget.here) {
    final here? => _nameOf(_inventory?[here.id] ?? here),
    null => '',
  };

  Widget? _moveHere(Record r) => switch (_mover) {
    final mover? => MoveHere(mover, r, to: _here),
    null => null,
  };

  Timer? _debounce;
  List<Record> _textHits = const [];
  List<Record> _smartHits = const [];
  bool _searching = false;
  bool _smartFailed = false;

  /// What the camera is looking for; empty when just browsing.
  List<Record> _targets = const [];
  Map<int, List<Record>>? _holders;

  /// Where the item itself may be, going by its photos.
  final _lookAlikes = LookAlikes();
  final _maybe = ValueNotifier(false);
  late final _suggestions = Suggestions(widget.store);
  String? _lookError;

  /// Whether a matching label is on screen.
  final _found = ValueNotifier(false);
  double _zoomStart = 1;

  /// Where the camera was last told to focus.
  ({Offset at, Key key})? _focus;

  /// What is being searched for by photo.
  Rect? _snap;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
    widget.store.addListener(_onRecords);
    _suggestions.addListener(_onSuggestion);
    if (widget.target case final target?) {
      _query.text = _nameOf(target);
      _targets = [target];
      _holders = _inventory?.holdersOf([target.id]);
      _lookFor(target);
    }
    _askForCamera();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ticker.dispose();
    _camera.dispose();
    _mover?.dispose();
    widget.store.removeListener(_onRecords);
    _suggestions.dispose();
    _query.dispose();
    _queryFocus.dispose();
    _elapsed.dispose();
    _found.dispose();
    _maybe.dispose();
    super.dispose();
  }

  Future<void> _askForCamera() async {
    final allowed = await askForCamera();
    if (mounted) setState(() => _cameraAllowed = allowed);
  }

  void _onRecords() => setState(() {
    // What holds the targets may have changed.
    if (_targets.isNotEmpty) {
      _holders = _inventory?.holdersOf(_targets.map((r) => r.id));
    }
  });

  String _nameOf(Record r) => _suggestions.nameFor(r) ?? r.name;

  void _onSuggestion() => setState(() {
    final target = widget.target;
    if (target != null &&
        _targets.singleOrNull?.id == target.id &&
        _query.text == target.name) {
      _query.text = _nameOf(target);
    }
  });

  void _onTick(Duration elapsed) {
    _tracker.tick(elapsed);
    final found =
        _holders != null &&
        _tracker.labels.any(
          (l) => _holders!.containsKey(_inventory?.resolve(l.link)?.id),
        );
    if (found && !_found.value) HapticFeedback.mediumImpact();
    _found.value = found;
    _lookAlikes.tick(elapsed);
    _maybe.value = _lookAlikes.any;
    _elapsed.value = elapsed;
  }

  void _onFrame(ScannedFrame frame) {
    if (_view.isEmpty || frame.size.isEmpty) return;
    final sites = widget.settings.labelSites;
    final detections = <Detection>[];
    for (final code in frame.codes) {
      if (parseLabelLink(code.text, sites) case final link?) {
        detections.add(
          Detection(link, [
            for (final c in code.corners) projectToView(c, frame.size, _view),
          ]),
        );
      }
    }
    _tracker.detect(detections, _elapsed.value);
    // With the item's own label in view there is nothing to guess. Its container's doesn't say where
    // inside it is.
    final certain = _tracker.labels.any(
      (l) => _inventory?.resolve(l.link)?.id == _targets.firstOrNull?.id,
    );
    _lookAlikes.show([
      if (_targets.length == 1 && !certain)
        for (final s in frame.spots) projectToView(s.at, frame.size, _view),
    ]);
  }

  /// Has the camera look for what is in [target]'s photos; null to stop.
  Future<void> _lookFor(Record? target) async {
    _camera.seek(const []);
    _lookAlikes.clear();
    _lookError = null;
    if (!canSpotLookAlikes || target == null || target.photos.isEmpty) return;
    try {
      final photos = await Future.wait(
        target.photos.take(3).map(widget.store.api.photo),
      );
      if (mounted && _targets.singleOrNull?.id == target.id) {
        _camera.seek(photos);
      }
    } catch (e) {
      if (mounted && _targets.singleOrNull?.id == target.id) {
        setState(() => _lookError = '$e');
      }
    }
  }

  void _onQuery(String text) {
    _debounce?.cancel();
    final query = text.trim();
    setState(() {
      _textHits = _inventory?.search(query) ?? const [];
      _smartHits = const [];
      _smartFailed = false;
      _searching = query.isNotEmpty;
      _targets = const [];
      _holders = null;
    });
    _lookFor(null);
    if (query.isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      List<Record>? hits;
      try {
        hits = (await widget.store.api.search(query)).records;
      } catch (_) {
        // Text matches still work without the server.
      }
      if (!mounted || _query.text.trim() != query) return;
      final known = {for (final r in _textHits) r.id};
      setState(() {
        _searching = false;
        _smartFailed = hits == null;
        _smartHits = [...?hits?.where((r) => !known.contains(r.id))];
      });
    });
  }

  void _seek(List<Record> targets) {
    if (targets.isEmpty) return;
    _queryFocus.unfocus();
    setState(() {
      _targets = targets;
      _holders = _inventory!.holdersOf(targets.map((r) => r.id));
    });
    _lookFor(targets.singleOrNull);
  }

  void _clear() {
    _query.clear();
    _onQuery('');
  }

  void _onTap(TapUpDetails details) {
    if (_queryFocus.hasFocus) {
      _queryFocus.unfocus();
      return;
    }
    final label = _tracker.hitTest(details.localPosition);
    final record = label == null ? null : _inventory?.resolve(label.link);
    if (widget.pick case final pick? when label != null && _inventory != null) {
      _pick(pick, label.link, record);
    } else if (record != null) {
      _showBox(record);
    } else if (_cameraAllowed == true &&
        _cameraError == null &&
        _camera.canFocus) {
      final at = details.localPosition;
      _camera.focus(Offset(at.dx / _view.width, at.dy / _view.height));
      setState(() => _focus = (at: at, key: UniqueKey()));
    }
  }

  void _pick(LabelPick pick, LabelLink link, Record? record) {
    final (:value, :why) = pick.choose(_inventory!, link, record);
    final messenger = ScaffoldMessenger.of(context)..clearSnackBars();
    if (value != null) {
      Navigator.pop(context, value);
    } else {
      messenger.showSnackBar(SnackBar(content: Text(why!)));
    }
  }

  /// Snaps what is around the finger, and shows the items that look like it.
  Future<void> _onHold(LongPressStartDetails details) async {
    final side = _view.shortestSide * 0.45;
    final at = details.localPosition;
    final part = Rect.fromLTWH(
      (at.dx - side / 2).clamp(0, _view.width - side),
      (at.dy - side / 2).clamp(0, _view.height - side),
      side,
      side,
    );
    await _searchBySight(
      part,
      () async => [
        await _camera.snap(
          Rect.fromLTWH(
            part.left / _view.width,
            part.top / _view.height,
            part.width / _view.width,
            part.height / _view.height,
          ),
        ),
      ],
    );
  }

  bool get _canSnap =>
      _cameraAllowed == true &&
      _cameraError == null &&
      _inventory != null &&
      _snap == null;

  /// Finds what looks like any of the photos that [take] gets, marking [part] of the view meanwhile.
  Future<void> _searchBySight(
    Rect part,
    Future<List<Uint8List>> Function() take,
  ) async {
    if (!_canSnap) return;
    _queryFocus.unfocus();
    HapticFeedback.mediumImpact();
    setState(() => _snap = part);
    try {
      final photos = await take();
      if (!mounted) return;
      final found = _lookingLike(photos)..ignore();
      final open = await showModalBottomSheet<Map<String, String>>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        constraints: BoxConstraints(maxHeight: _view.height * 0.6),
        builder: (_) => _LooksLike(
          photo: photos[photos.length ~/ 2],
          found: found,
          api: widget.store.api,
          inventory: _inventory!,
          nameOf: _nameOf,
          mover: _mover,
          here: _here,
        ),
      );
      if (open != null && mounted) Navigator.pop(context, open);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Couldn’t take a photo: $e')));
      }
    } finally {
      if (mounted) setState(() => _snap = null);
    }
  }

  /// Each record by the photo it looks most like, the best first.
  Future<SearchResult> _lookingLike(List<Uint8List> photos) async {
    final results = await Future.wait(
      photos.map(widget.store.api.searchByPhoto),
    );
    final best = <int, Record>{};
    for (final r in results.expand((result) => result.records)) {
      final other = best[r.id];
      if (other == null || (r.photoScore ?? 0) > (other.photoScore ?? 0)) {
        best[r.id] = r;
      }
    }
    return (
      records: best.values.toList()
        ..sort((a, b) => (b.photoScore ?? 0).compareTo(a.photoScore ?? 0)),
      partial: results.any((result) => result.partial),
    );
  }

  Future<void> _showBox(Record box) async {
    final inventory = _inventory!;
    final open = await showModalBottomSheet<Map<String, String>>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final children = inventory.childrenOf(box.id);
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(
                  _nameOf(box),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                subtitle: Text(
                  [
                    if (box.ref != null && box.ref != box.name) box.ref!,
                    if (inventory.containersOf(box.id).isNotEmpty)
                      _path(inventory.containersOf(box.id)),
                    if ((box.description ?? '').isNotEmpty) box.description!,
                  ].join('\n'),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    ?_moveHere(box),
                    FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, {'r': '${box.id}'}),
                      child: const Text('Open'),
                    ),
                  ],
                ),
              ),
              const Divider(),
              if (children.isEmpty) const ListTile(title: Text('Empty')),
              for (final c in children)
                ListTile(
                  leading: _holders?.containsKey(c.id) ?? false
                      ? const Icon(Icons.check_circle, color: hitColor)
                      : Icon(
                          inventory.childrenOf(c.id).isEmpty
                              ? Icons.label_outline
                              : Icons.inventory_2_outlined,
                        ),
                  title: Text(c.name),
                  trailing: c.quantity == null ? null : Text('×${c.quantity}'),
                  onTap: () => Navigator.pop(context, inventory.linkTo(c)),
                ),
            ],
          ),
        );
      },
    );
    if (open != null && mounted) Navigator.pop(context, open);
  }

  static String? _problem(Mover? mover, Record r) =>
      switch (mover?.problem(r)) {
        final why? => 'Couldn’t move it: $why',
        null => null,
      };

  static String _path(List<Record> containers) =>
      containers.map((r) => r.name).join(' › ');

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    resizeToAvoidBottomInset: false,
    body: Stack(
      fit: StackFit.expand,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (_view != constraints.biggest) {
              _view = constraints.biggest;
              _tracker.clear();
              _lookAlikes.clear();
            }
            return GestureDetector(
              // The camera view ignores touches, so claim them here.
              behavior: HitTestBehavior.opaque,
              onTapUp: _onTap,
              onLongPressStart: widget.pick == null ? _onHold : null,
              onScaleStart: (_) => _zoomStart = _camera.zoom.value,
              onScaleUpdate: (d) {
                if (d.pointerCount < 2) return;
                _camera.setZoom(_zoomStart * d.scale);
              },
              child: _cameraView(),
            );
          },
        ),
        if (_inventory case final inventory?)
          IgnorePointer(
            child: CustomPaint(
              painter: FinderOverlay(
                tracker: _tracker,
                inventory: inventory,
                holders: _holders,
                pickable: switch (widget.pick) {
                  final pick? =>
                    (link, r) => pick.choose(inventory, link, r).value != null,
                  null => null,
                },
                lookAlikes: _lookAlikes,
                sought: switch (_targets) {
                  [final only] => _nameOf(only),
                  _ => null,
                },
                elapsed: () => _elapsed.value,
                repaint: _elapsed,
              ),
            ),
          ),
        if (_snap case final part?)
          Positioned.fromRect(
            rect: part,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white, width: 3),
                ),
              ),
            ),
          ),
        if (_focus case (:final at, :final key)) FocusRing(key: key, at: at),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                switch (widget.pick) {
                  final pick? => _pickBar(pick),
                  null => _searchBar(),
                },
                if (_inventory == null && widget.store.error != null)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.error_outline),
                      title: Text(
                        'Could not load records: ${widget.store.error}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Retry',
                        icon: const Icon(Icons.refresh),
                        onPressed: widget.store.reload,
                      ),
                    ),
                  )
                else if (_inventory == null)
                  const LinearProgressIndicator(),
                if (_query.text.trim().isNotEmpty && _targets.isEmpty)
                  Flexible(child: _results())
                else
                  const Spacer(),
                ZoomReset(_camera),
                _stats(),
                if (widget.pick == null &&
                    _cameraAllowed == true &&
                    _cameraError == null &&
                    (_query.text.trim().isEmpty || _targets.isNotEmpty))
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: FloatingActionButton(
                        heroTag: null,
                        tooltip: 'Search by what the camera sees',
                        onPressed: _canSnap
                            ? () => _searchBySight(
                                Offset.zero & _view,
                                _camera.snapAll,
                              )
                            : null,
                        child: const Icon(Icons.image_search),
                      ),
                    ),
                  ),
                if (_targets.isNotEmpty) _status(),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _cameraView() {
    if (_cameraAllowed == null) return const SizedBox.expand();
    if (_cameraAllowed! && _cameraError == null) {
      return LabelCamera(
        controller: _camera,
        onFrame: _onFrame,
        onError: (e) => setState(() => _cameraError = e),
        onLookError: (e) => setState(() => _lookError = e),
      );
    }
    if (_cameraError case final problem?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Text(
                problem,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
              FilledButton(
                onPressed: () => setState(() => _cameraError = null),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    return const Center(
      child: FilledButton(
        onPressed: openAppSettings,
        child: Text('Allow the camera in settings'),
      ),
    );
  }

  Widget _stats() => ValueListenableBuilder(
    valueListenable: _camera.stats,
    builder: (context, stats, _) => stats == null
        ? const SizedBox.shrink()
        : DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                stats,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
  );

  Widget _searchBar() => SearchBar(
    controller: _query,
    focusNode: _queryFocus,
    enabled: _inventory != null,
    hintText: 'Find an item…',
    leading: const BackButton(),
    textInputAction: TextInputAction.search,
    onChanged: _onQuery,
    onSubmitted: (_) => _seek(_textHits.isNotEmpty ? _textHits : _smartHits),
    trailing: [
      if (_query.text.isNotEmpty)
        IconButton(
          tooltip: 'Clear',
          icon: const Icon(Icons.close),
          onPressed: _clear,
        ),
      TorchButton(_camera),
    ],
  );

  Widget _pickBar(LabelPick pick) => Card(
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: const BackButton(),
      title: Text(pick.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(pick.hint),
      trailing: TorchButton(_camera),
    ),
  );

  Widget _results() {
    final hits = [..._textHits, ..._smartHits];
    return Card(
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          if (_textHits.length > 1)
            ListTile(
              leading: const Icon(Icons.select_all),
              title: Text('Look for all ${_textHits.length} text matches'),
              onTap: () => _seek(_textHits),
            ),
          for (final r in hits)
            ListTile(
              title: Text(_nameOf(r)),
              subtitle: _Whereabouts(r, inventory: _inventory!, mover: _mover),
              trailing: _moveHere(r),
              onTap: () => _seek([r]),
            ),
          if (_searching)
            const LinearProgressIndicator()
          else if (_smartFailed)
            const ListTile(title: Text('Smart search unavailable'))
          else if (hits.isEmpty)
            const ListTile(title: Text('No matches')),
        ],
      ),
    );
  }

  /// How to go about finding [only], or all targets.
  String _hint(Record? only) {
    bool labelled(Record r) => (r.ref ?? '').trim().isNotEmpty;
    if (only == null) {
      return _holders!.keys.map((id) => _inventory![id]!).any(labelled)
          ? 'Not in view – pan across the labels'
          : 'None of them, nor what they are in, has a label to look for';
    }
    final labels = [
      if (labelled(only)) only.ref!.trim(),
      ?_inventory!
          .containersOf(only.id)
          .where(labelled)
          .lastOrNull
          ?.ref!
          .trim(),
    ].join(' or ');
    final recognisable =
        canSpotLookAlikes && only.photos.isNotEmpty && _lookError == null;
    return switch ((recognisable, labels.isNotEmpty)) {
      (true, true) => 'Not in view – look for label $labels, or the item',
      (false, true) => 'Not in view – look for label $labels',
      (true, false) => 'Not spotted yet – pan slowly, or move closer',
      (false, false) =>
        canSpotLookAlikes && only.photos.isEmpty
            ? 'It has no label or photo to find it by'
            : 'It has no label to look for',
    };
  }

  Widget _status() {
    final only = _targets.length == 1 ? _targets.single : null;
    final containers = only == null
        ? const <Record>[]
        : _inventory!.containersOf(only.id);
    return ListenableBuilder(
      listenable: Listenable.merge([_found, _maybe, _mover]),
      builder: (context, _) {
        final found = _found.value;
        return Card(
          child: ListTile(
            leading: Icon(
              found ? Icons.check_circle : Icons.search,
              color: found ? hitColor : null,
            ),
            title: Text(
              only == null ? '${_targets.length} matches' : _nameOf(only),
            ),
            subtitle: Text(
              [
                if (containers.isNotEmpty) 'In ${_path(containers)}',
                found
                    ? 'In view'
                    : _maybe.value
                    ? 'Dashed circles look like it, but may not be it'
                    : _hint(only),
                if (only != null) ?_problem(_mover, only),
                if (_lookError != null) 'Can’t compare its photos: $_lookError',
              ].join('\n'),
            ),
            trailing: only == null
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 8,
                    children: [
                      ?_moveHere(only),
                      FilledButton.tonal(
                        onPressed: () =>
                            Navigator.pop(context, _inventory!.linkTo(only)),
                        child: const Text('Open'),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

/// The items that look most like [photo].
/// Where [record] is, and how moving it went.
class _Whereabouts extends StatelessWidget {
  const _Whereabouts(this.record, {required this.inventory, this.mover});

  final Record record;
  final Inventory inventory;
  final Mover? mover;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([mover]),
    builder: (context, _) => Text(
      _FinderPageState._problem(mover, record) ??
          _FinderPageState._path(
            (mover?.store.inventory ?? inventory).containersOf(record.id),
          ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );
}

class _LooksLike extends StatelessWidget {
  const _LooksLike({
    required this.photo,
    required this.found,
    required this.api,
    required this.inventory,
    required this.nameOf,
    required this.mover,
    required this.here,
  });

  final Uint8List photo;
  final Future<SearchResult> found;
  final Api api;
  final Inventory inventory;
  final String Function(Record) nameOf;

  /// Moves to the container that is called [here].
  final Mover? mover;
  final String here;

  /// The server ranks everything with a photo.
  static const _most = 12;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: FutureBuilder(
      future: found,
      builder: (context, answer) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            leading: _square(Image.memory(photo, fit: BoxFit.cover)),
            title: Text(
              'Items that look like this',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            subtitle: mover == null
                ? null
                : Text.rich(
                    TextSpan(
                      children: [
                        const WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Icon(Icons.move_to_inbox, size: 16),
                        ),
                        TextSpan(text: ' moves it to $here'),
                      ],
                    ),
                  ),
          ),
          if (answer.hasError)
            ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text('Search failed: ${answer.error}'),
            )
          else if (answer.data case final result?) ...[
            if (result.records.isEmpty) const ListTile(title: Text('None')),
            for (final r in result.records.take(_most))
              ListTile(
                leading: _square(
                  r.photos.isEmpty
                      ? const Icon(Icons.label_outline)
                      : Photo(api, r.photos.first),
                ),
                title: Text(nameOf(r)),
                subtitle: _Whereabouts(r, inventory: inventory, mover: mover),
                trailing: mover == null ? null : MoveHere(mover!, r, to: here),
                onTap: () => Navigator.pop(context, inventory.linkTo(r)),
              ),
          ] else
            const LinearProgressIndicator(),
        ],
      ),
    ),
  );

  static Widget _square(Widget child) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: SizedBox.square(dimension: 56, child: child),
  );
}
