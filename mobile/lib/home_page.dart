import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'app_router.dart';
import 'bring_page.dart';
import 'commands.dart';
import 'finder_page.dart';
import 'inventory.dart';
import 'label_pick.dart';
import 'labels_page.dart';
import 'place.dart';
import 'platform.dart';
import 'new_photo.dart';
import 'photo_drop.dart';
import 'recents.dart';
import 'record_actions.dart';
import 'record_card.dart';
import 'record_details.dart';
import 'record_drag.dart';
import 'record_search.dart';
import 'record_store.dart';
import 'session.dart';
import 'settings.dart';
import 'settings_page.dart';
import 'suggestions.dart';
import 'trials.dart';
import 'upload_card.dart';
import 'uploads.dart';

/// Browses and searches the records.
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.settings,
    required this.onSettings,
    required this.session,
    required this.router,
    @visibleForTesting this.store,
  });

  final Settings settings;
  final Future<void> Function(Settings) onSettings;
  final Session session;
  final AppRouter router;
  final RecordStore? store;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _gap = 12.0;

  /// How wide a window needs to be to show details beside the list.
  static const _roomy = 1000.0;

  late final _store =
      widget.store ??
      RecordStore(widget.session.api, uploads: widget.session.uploads);
  late final _search = RecordSearch(_store);
  late final _suggestions = Suggestions(_store);
  late final _actions = RecordActions(
    context,
    store: _store,
    router: _router,
    settings: () => widget.settings,
    find: _find,
    scan: _scan,
  );
  late final _changes = Listenable.merge([
    _store,
    _search,
    _suggestions,
    _store.uploads,
    findOnTrial,
    widget.router,
    widget.session,
  ]);
  late final AppLifecycleListener _lifecycle;

  late final _text = TextEditingController(text: _query);
  final _textFocus = FocusNode();
  Timer? _debounce;

  final _scroll = ScrollController();

  /// Has the focus unless something in the page does, so that the page's keys work.
  final _keys = FocusScopeNode(
    // As pages do, so that Tab still reaches the browser's own controls.
    traversalEdgeBehavior: kIsWeb
        ? TraversalEdgeBehavior.leaveFlutterView
        : TraversalEdgeBehavior.closedLoop,
  );

  /// The record highlighted, which keys act on.
  int? _cursor;

  /// Where in the list it was last.
  int _cursorAt = 0;

  /// What to highlight in the list opened next.
  int? _cursorNext;

  /// Whether to highlight the first record once there are any.
  bool _wantFirst = false;

  /// The list and the record picked out by the link that [_cursor] was last set for.
  Object? _list;
  int? _picked;

  /// The highlighted record already scrolled to.
  int? _shown;
  int _columns = 1;

  /// Photos are being held over the page, or over one record in it.
  bool _dropping = false;
  Record? _dropOnto;

  /// A record is being dragged.
  bool _dragging = false;
  Offset _dragAt = Offset.zero;
  EdgeDraggingAutoScroller? _autoScroll;

  AppRouter get _router => widget.router;
  String get _query => _router.query['q'] ?? '';

  Place get _place => switch (_store.inventory) {
    final inventory? => resolvePlace(_router.query, inventory),
    null => const Place(),
  };

  List<Record> get _records => _search.active
      ? _search.results
      : _store.inventory?.childrenOf(_place.id) ?? const [];

  Record? get _highlighted =>
      _records.where((r) => r.id == _cursor).firstOrNull;

  /// The container searched from, by name, if [r] can be moved there.
  String? _hereFor(Record r) => switch (_place.container) {
    final here? when _search.active && _store.inventory!.canHold(here.id, r) =>
      _suggestions.nameFor(here) ?? here.name,
    _ => null,
  };

  /// New items on their way into the container showing.
  List<Upload> get _arriving {
    final inventory = _store.inventory;
    if (inventory == null || _search.active) return const [];
    return [
      for (final u in _store.uploads.into(_place.id))
        // The record itself shows as soon as there is one.
        if (inventory[u.record ?? 0] == null) u,
    ];
  }

  /// The last upload [_followUploads] saw.
  Upload? _newest;

  /// New items show at the top, so goes there to show one.
  void _followUploads() {
    final newest = _store.uploads.all.lastOrNull;
    if (newest == _newest) return;
    _newest = newest;
    if (newest == null || !_arriving.contains(newest)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  bool get _wide => MediaQuery.sizeOf(context).width >= _roomy;

  /// Tells apart the lists that can show.
  Object get _listKey => (
    _place.id,
    _query,
    _router.query['like'],
    _router.query['photo'],
    _search.active ? (_search.kinds, _search.everywhere) : null,
  );

  @override
  void initState() {
    super.initState();
    _router.addListener(_follow);
    _address = widget.session.address;
    widget.session.addListener(_followAddress);
    _store
      ..addListener(_follow)
      ..start();
    _search.addListener(_followList);
    _store.uploads.addListener(_followUploads);
    _lifecycle = AppLifecycleListener(
      onResume: _store.resume,
      // It may be closed without another word.
      onHide: () => rememberPlace(_place.id),
    );
    _actions.recoverPhotos();
  }

  late Uri _address;

  /// Where [_stay] is being timed.
  int _stayingIn = 0;
  Timer? _stay;

  /// Remembers the container showing, unless it is only passed through.
  void _followPlace() {
    final id = _place.id;
    if (id == _stayingIn) return;
    _stayingIn = id;
    _stay?.cancel();
    _stay = Timer(const Duration(seconds: 3), () => rememberPlace(id));
  }

  void _followAddress() {
    if (_address == widget.session.address) return;
    _address = widget.session.address;
    _store.reconnect();
  }

  /// The record a search for similar ones began from.
  int? get _like => int.tryParse(_router.query['like'] ?? '');

  @override
  void dispose() {
    _debounce?.cancel();
    _stay?.cancel();
    _autoScroll?.stopAutoScroll();
    _router.removeListener(_follow);
    widget.session.removeListener(_followAddress);
    _store.uploads.removeListener(_followUploads);
    _lifecycle.dispose();
    _search.dispose();
    _suggestions.dispose();
    _store.dispose();
    _text.dispose();
    _textFocus.dispose();
    _keys.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the search in step with the link showing.
  void _follow() {
    if (_store.inventory == null) return;
    _followPlace();
    if (_text.text.trim() != _query) {
      // Not while typing: what is typed reaches the link a moment later.
      if (!(_debounce?.isActive ?? false)) _text.text = _query;
    }
    _search.show(
      _query,
      _place.id,
      like: _like,
      photo: _actions.searchPhotos[_router.query['photo']],
    );
    _followList();
  }

  /// Keeps the highlight on something in the list showing.
  void _followList() {
    final list = _listKey;
    if (list != _list) {
      _list = list;
      _picked = null;
      _cursor = _cursorNext;
      _cursorNext = null;
      _cursorAt = 0;
    }
    if (_search.active && _search.running) return;
    final picked = _place.selected?.id;
    if (picked != _picked) {
      _picked = picked;
      _cursor = picked ?? _cursor;
    }
    final records = _records;
    if (_wantFirst) {
      _wantFirst = false;
      _cursor = records.firstOrNull?.id;
    }
    if (_cursor == null) return;
    final at = records.indexWhere((r) => r.id == _cursor);
    if (at >= 0) {
      _cursorAt = at;
    } else {
      // Deleted or moved away, so the next takes its place.
      _cursor = records.isEmpty
          ? null
          : records[math.min(_cursorAt, records.length - 1)].id;
    }
  }

  void _highlight(int? id) => setState(() {
    _cursor = id;
    _followList();
  });

  /// Gives the keys back to the page.
  void _releaseFocus() {
    if (!_keys.hasPrimaryFocus) FocusManager.instance.primaryFocus?.unfocus();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || _store.inventory == null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      if (key != LogicalKeyboardKey.keyK ||
          keyboard.isAltPressed ||
          event is KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      _showCommands();
      return KeyEventResult.handled;
    }
    if (_textFocus.hasFocus) {
      // An input method uses these too.
      if (_text.value.composing.isValid) return KeyEventResult.ignored;
      if (key == LogicalKeyboardKey.escape) {
        _textFocus.unfocus();
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _textFocus.unfocus();
        _wantFirst = true;
        _submit(_text.text);
        _highlight(_cursor);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    final step = switch (key) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowUp => -_columns,
      LogicalKeyboardKey.arrowDown => _columns,
      _ => null,
    };
    if (step != null) {
      _step(step);
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      if (_cursor != null) {
        _highlight(null);
      } else if (_search.active) {
        _clearSearch();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    // It presses whatever has the focus.
    if (key == LogicalKeyboardKey.enter && !_keys.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    for (final c in _commands()) {
      if (c.run != null && c.keys.any((k) => k.accepts(event))) {
        c.run!();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _step(int by) {
    _releaseFocus();
    final records = _records;
    if (records.isEmpty || _search.running) return;
    if (_highlighted == null) return _highlight(records.first.id);
    final to = _cursorAt + by;
    if (to < 0) return;
    if (to < records.length) return _highlight(records[to].id);
    // Down to a last row that is shorter.
    if (_cursorAt ~/ _columns < (records.length - 1) ~/ _columns) {
      _highlight(records.last.id);
    }
  }

  /// What the keyboard and the command palette can do now.
  List<Command> _commands() {
    final place = _place;
    final container = place.container;
    final highlighted = _highlighted;
    // What the details beside the list are of.
    final subject = highlighted ?? container;
    final searching = _search.active && !_search.byPhoto;
    final k = _search.kinds;
    VoidCallback? act(RecordAction action, Record? r) =>
        r == null ? null : () => _actions.run(action, r);
    Hotkey letter(String label, LogicalKeyboardKey key, {bool shift = false}) =>
        Hotkey(label, key, shift: shift);
    Command toggle(
      String what,
      bool on,
      SearchKinds Function(bool) change,
      Hotkey key,
    ) => Command(
      '${on ? 'Don’t search' : 'Search'} $what',
      on ? Icons.check_box_outlined : Icons.check_box_outline_blank,
      searching ? () => _search.setKinds(change(!on)) : null,
      [key],
    );
    final of = subject == null ? '' : ' ${subject.name}';
    final inside = highlighted == null ? '' : ' ${highlighted.name}';
    return [
      Command('Search', Icons.search, _textFocus.requestFocus, const [
        Hotkey.character('/'),
      ]),
      Command(
        'Open$inside',
        Icons.folder_open,
        highlighted == null ? null : () => _enter(highlighted),
        const [Hotkey('Enter', LogicalKeyboardKey.enter)],
      ),
      Command(
        'Go up a level',
        Icons.arrow_upward,
        container == null ? null : () => _goUp(container),
        const [Hotkey('Backspace', LogicalKeyboardKey.backspace)],
      ),
      Command(
        'New item in ${container?.name ?? 'World'}',
        Icons.add,
        () => _actions.add(place.id),
        [letter('N', LogicalKeyboardKey.keyN)],
      ),
      Command(
        'New item inside$inside',
        Icons.add,
        act(RecordAction.addInside, highlighted),
        [letter('Shift+N', LogicalKeyboardKey.keyN, shift: true)],
      ),
      Command('Edit$of', Icons.edit_outlined, act(RecordAction.edit, subject), [
        letter('E', LogicalKeyboardKey.keyE),
      ]),
      Command(
        'Move$of',
        Icons.drive_file_move_outline,
        act(RecordAction.move, subject),
        [letter('M', LogicalKeyboardKey.keyM)],
      ),
      Command(
        'Move$inside to ${container?.name ?? 'here'}',
        Icons.move_to_inbox,
        highlighted == null || _hereFor(highlighted) == null
            ? null
            : act(RecordAction.moveHere, highlighted),
        [letter('Shift+M', LogicalKeyboardKey.keyM, shift: true)],
      ),
      Command(
        'Move items to ${container?.name ?? 'here'}',
        Icons.move_to_inbox,
        container == null ? null : () => _bring(container),
        [letter('B', LogicalKeyboardKey.keyB)],
      ),
      Command(
        'Delete$inside',
        Icons.delete_outline,
        act(RecordAction.delete, highlighted),
        [
          letter('D', LogicalKeyboardKey.keyD),
          letter('Del', LogicalKeyboardKey.delete),
        ],
      ),
      if (canTakePhoto) ...[
        Command(
          'Add a photo to$of',
          Icons.add_a_photo_outlined,
          act(RecordAction.addPhoto, subject),
          [letter('P', LogicalKeyboardKey.keyP)],
        ),
        Command(
          'New item from a photo in ${container?.name ?? 'World'}',
          Icons.photo_camera_outlined,
          () => _actions.addFromPhoto(place.id),
          [letter('C', LogicalKeyboardKey.keyC)],
        ),
        Command(
          'New item from a photo inside$inside',
          Icons.photo_camera_outlined,
          act(RecordAction.photoInside, highlighted),
          [letter('Shift+C', LogicalKeyboardKey.keyC, shift: true)],
        ),
      ],
      Command(
        'Find items like$of',
        Icons.image_search,
        subject == null || subject.photos.isEmpty
            ? null
            : act(RecordAction.similar, subject),
        [letter('Shift+S', LogicalKeyboardKey.keyS, shift: true)],
      ),
      Command('Search by photo', Icons.image_search, _actions.searchByPhoto),
      if (canFindByCamera) Command('Find with camera', Icons.view_in_ar, _find),
      Command(
        _search.everywhere ? 'Search only here' : 'Search everywhere',
        Icons.public,
        searching && container != null
            ? () => _search.setEverywhere(!_search.everywhere)
            : null,
        [letter('G', LogicalKeyboardKey.keyG)],
      ),
      toggle(
        'text',
        k.text,
        (on) => k.copyWith(text: on),
        letter('T', LogicalKeyboardKey.keyT),
      ),
      toggle(
        'by meaning',
        k.meaning,
        (on) => k.copyWith(meaning: on),
        letter('W', LogicalKeyboardKey.keyW),
      ),
      toggle(
        'photos',
        k.photos,
        (on) => k.copyWith(photos: on),
        letter('I', LogicalKeyboardKey.keyI),
      ),
      toggle(
        'AI suggestions',
        k.suggestions,
        (on) => k.copyWith(suggestions: on),
        letter('S', LogicalKeyboardKey.keyS),
      ),
      Command('Print labels', Icons.qr_code_2, () => _printLabels(place)),
      Command('Settings', Icons.settings_outlined, _openSettings),
      Command(
        'Show all commands',
        Icons.keyboard_outlined,
        _showCommands,
        const [Hotkey.character('?')],
      ),
    ];
  }

  void _showCommands() {
    _textFocus.unfocus();
    showCommands(
      context,
      // It is what is showing.
      commands: [
        for (final c in _commands())
          if (c.run != _showCommands) c,
      ],
      inventory: _store.inventory!,
      onOpen: (r) => _open(_store.inventory!.linkTo(r)),
    );
  }

  /// The record showing at a point on the screen.
  Record? _recordAt(Offset at) {
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hit, at, View.of(context).viewId);
    return hit.path
        .map((e) => e.target)
        .whereType<RenderMetaData>()
        .map((t) => t.metaData)
        .whereType<Record>()
        .firstOrNull;
  }

  void _onPhotosOver(Offset? at) {
    final onto = at == null ? null : _recordAt(at);
    if (_dropping == (at != null) && onto?.id == _dropOnto?.id) return;
    setState(() {
      _dropping = at != null;
      _dropOnto = onto;
    });
  }

  void _onPhotos(List<NewPhoto> photos, Offset at) {
    final onto = _recordAt(at);
    onto == null
        ? _actions.add(_place.id, photos: photos)
        : _actions.addPhotos(onto, photos);
  }

  /// Scrolls while a record is dragged near the top or bottom.
  void _onDragMove(PointerMoveEvent event) {
    if (!_dragging) return;
    final scroller = _autoScroll ??= EdgeDraggingAutoScroller(
      _scroll.position.context as ScrollableState,
      velocityScalar: 30,
      onScrollViewScrolled: () => _autoScroll?.startAutoScrollIfNecessary(
        Rect.fromCircle(center: _dragAt, radius: 48),
      ),
    );
    _dragAt = event.position;
    scroller.startAutoScrollIfNecessary(
      Rect.fromCircle(center: _dragAt, radius: 48),
    );
  }

  void _onDragEnd() {
    _dragging = false;
    _autoScroll?.stopAutoScroll();
    _autoScroll = null;
  }

  /// Does what a click would, except that details beside the list give way to the photos.
  void _enter(Record r) {
    if (_store.inventory!.childrenOf(r.id).isNotEmpty) {
      _wantFirst = true;
      _openContainer(r.id);
    } else if (!_wide) {
      _showDetails(r);
    } else if (r.photos.isNotEmpty) {
      openPhotos(context, _store.api, r.photos, 0);
    }
  }

  void _goUp(Record container) {
    _cursorNext = container.id;
    _openContainer(container.parentId ?? 0);
  }

  void _onText(String text) {
    _debounce?.cancel();
    if (text.trim().isEmpty) return _submit(text);
    _debounce = Timer(const Duration(milliseconds: 500), () => _submit(text));
  }

  void _submit(String text) {
    _debounce?.cancel();
    final query = {..._router.query}
      ..remove('q')
      ..remove('like')
      ..remove('photo')
      // A search replaces whatever was picked out.
      ..remove('i');
    if (_place.id != 0) query['r'] = '${_place.id}';
    if (text.trim().isNotEmpty) query['q'] = text.trim();
    // One step back from the results is where the search began.
    _query.isEmpty && query.containsKey('q')
        ? _router.open(query)
        : _router.replace(query);
  }

  void _clearSearch() {
    _text.clear();
    _textFocus.unfocus();
    _submit('');
  }

  void _open(Query query) {
    _textFocus.unfocus();
    _router.open(query);
  }

  void _openContainer(int id) => _open(id == 0 ? const {} : {'r': '$id'});

  void _onBack() {
    if (_textFocus.hasFocus) return _textFocus.unfocus();
    // The first thing shown may have been a link into the middle of things.
    _router.canGoBack ? _router.back() : _router.replace(const {});
  }

  Future<void> _showDetails(Record record) async {
    _textFocus.unfocus();
    if (_wide) {
      return _highlight(record.id == _place.container?.id ? null : record.id);
    }
    final link = await showRecordDetails(
      context,
      record: record,
      inventory: _store.inventory!,
      api: _store.api,
      suggestion: () => _suggestions.of(record),
      suggesting: () => _suggestions.pending(record),
      suggestFailure: () => _suggestions.failure(record),
      onRetrySuggestion: () => _suggestions.retry(record),
      nameOf: (r) => _suggestions.nameFor(r) ?? r.name,
      here: _hereFor(record),
      refresh: _suggestions,
      onAction: (action) => _actions.run(action, record),
    );
    if (link != null && mounted) _open(link);
  }

  Future<void> _openSite(Query query, {String path = '/'}) =>
      openSite(context, widget.session, query: query, path: path);

  void _printLabels(Place place) {
    _textFocus.unfocus();
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => LabelsPage(
          store: _store,
          // Never the LAN address, which works only at home.
          site: widget.settings.labelSite ?? widget.settings.server,
          container: place.container,
        ),
      ),
    );
  }

  void _openSettings() {
    _textFocus.unfocus();
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(
          settings: widget.settings,
          onSettings: widget.onSettings,
          session: widget.session,
          store: _store,
        ),
      ),
    );
  }

  Future<void> _find([Record? target]) async {
    _textFocus.unfocus();
    final link = await Navigator.push<Query>(
      context,
      MaterialPageRoute(
        builder: (_) => FinderPage(
          settings: widget.settings,
          store: _store,
          target: target,
          here: _place.container,
        ),
      ),
    );
    if (link != null && mounted) _open(link);
  }

  /// Moves things from elsewhere into the container showing.
  void _bring(Record here) {
    _textFocus.unfocus();
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => BringPage(
          store: _store,
          here: here.id,
          nameOf: (r) => _suggestions.nameFor(r) ?? r.name,
          names: _suggestions,
          scan: canFindByCamera
              ? () => _scan(LabelPick.bring(_store.inventory![here.id] ?? here))
              : null,
        ),
      ),
    );
  }

  /// Nothing at the top level, which holds only containers for the most part.
  Widget _bringButton(Place place) => switch (place.container) {
    final here? => IconButton(
      tooltip: withKey('Move items here', 'B'),
      icon: const Icon(Icons.move_to_inbox),
      onPressed: () => _bring(here),
    ),
    null => const SizedBox.shrink(),
  };

  Future<T?> _scan<T>(LabelPick pick) => Navigator.push<T>(
    context,
    MaterialPageRoute(
      builder: (_) =>
          FinderPage(settings: widget.settings, store: _store, pick: pick),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) {
      final place = _place;
      return PopScope(
        canPop: !_router.canGoBack && _router.query.isEmpty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _onBack();
        },
        child: FocusScope(
          node: _keys,
          autofocus: true,
          onKeyEvent: _onKey,
          child: PhotoDrop(
            enabled: _store.inventory != null,
            onOver: _onPhotosOver,
            onDrop: _onPhotos,
            child: DropHint(
              text: !_dropping
                  ? null
                  : _dropOnto == null
                  ? 'New item in ${place.container?.name ?? 'World'}'
                  : 'Add photos to ${_dropOnto!.name}',
              child: _wide ? _wideLayout(place) : _narrowLayout(place),
            ),
          ),
        ),
      );
    },
  );

  Widget _narrowLayout(Place place) => Scaffold(
    body: SafeArea(bottom: false, child: _listing(place, _searchBar(place))),
    bottomNavigationBar: _store.inventory == null
        ? null
        : BottomAppBar(
            child: Row(
              children: [
                _searchByPhotoButton,
                _bringButton(place),
                Expanded(
                  // Shrinks for large text on a small phone.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: _mainButtons(place, elevation: 0),
                  ),
                ),
              ],
            ),
          ),
  );

  Widget _wideLayout(Place place) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _listing(
              place,
              Row(
                spacing: 4,
                children: [
                  Expanded(child: _searchBar(place)),
                  if (_store.inventory != null) ...[
                    _searchByPhotoButton,
                    _bringButton(place),
                  ],
                ],
              ),
            ),
          ),
          const VerticalDivider(width: 1),
          SizedBox(
            width: (MediaQuery.sizeOf(context).width * 0.36).clamp(360, 560),
            child: _pane(place),
          ),
        ],
      ),
    ),
    floatingActionButton: _store.inventory == null ? null : _mainButtons(place),
    floatingActionButtonLocation: FloatingActionButtonLocation.startFloat,
  );

  Widget _mainButtons(Place place, {double? elevation}) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 12,
    children: [
      FloatingActionButton(
        heroTag: null,
        elevation: elevation,
        tooltip: withKey('New item', 'N'),
        onPressed: () => _actions.add(place.id),
        child: const Icon(Icons.add),
      ),
      if (canTakePhoto)
        FloatingActionButton(
          heroTag: null,
          elevation: elevation,
          tooltip: withKey('New item from a photo', 'C'),
          onPressed: () => _actions.addFromPhoto(place.id),
          child: const Icon(Icons.add_a_photo_outlined),
        ),
      if (canFindByCamera)
        FloatingActionButton.extended(
          heroTag: null,
          elevation: elevation,
          onPressed: _find,
          icon: const Icon(Icons.view_in_ar),
          label: const Text('Find'),
        ),
    ],
  );

  Widget get _searchByPhotoButton => IconButton(
    tooltip: 'Search by photo',
    icon: const Icon(Icons.image_search),
    onPressed: _actions.searchByPhoto,
  );

  /// The records showing, under [bar] and what else there is to say about them.
  Widget _listing(Place place, Widget bar) => Column(
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 0), child: bar),
      if (_search.active && !_search.byPhoto) _filters(place),
      _Breadcrumbs(
        nameOf: (r) => _suggestions.nameFor(r) ?? r.name,
        path: [
          if (place.container case final container?) ...[
            ..._store.inventory!.containersOf(container.id),
            container,
          ],
        ],
        inventory: _store.inventory,
        onOpen: _openContainer,
        onDetails: _showDetails,
        onDrop: _actions.moveInto,
      ),
      if (place.id == 0 && !_search.active) ?_recents(),
      ..._notices(place),
      Expanded(child: _body(place)),
    ],
  );

  /// Ways back to where time was last spent.
  Widget? _recents() {
    final inventory = _store.inventory;
    final places = [for (final id in recentPlaces) ?inventory?[id]];
    if (places.isEmpty) return null;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          spacing: 8,
          children: [
            for (final r in places)
              ActionChip(
                avatar: const Icon(Icons.history),
                label: Text(_suggestions.nameFor(r) ?? r.name),
                tooltip: 'In ${pathOf(inventory!.containersOf(r.id))}',
                onPressed: () => _openContainer(r.id),
              ),
          ],
        ),
      ),
    );
  }

  /// The details of what is highlighted, or else of where this is.
  Widget _pane(Place place) {
    final highlighted = _highlighted;
    final record = highlighted ?? place.container;
    if (record == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            hasKeyboard
                ? 'Choose an item to see it here.\nPress ? for what the keyboard can do.'
                : 'Choose an item to see it here.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final inventory = _store.inventory!;
    return MetaData(
      metaData: record,
      behavior: HitTestBehavior.opaque,
      child: DetailsPane(
        key: ValueKey(record.id),
        details: RecordDetails(
          record: record,
          inventory: inventory,
          api: _store.api,
          suggestion: _suggestions.of(record),
          suggesting: _suggestions.pending(record),
          suggestFailure: _suggestions.failure(record),
          onRetrySuggestion: () => _suggestions.retry(record),
          nameOf: (r) => _suggestions.nameFor(r) ?? r.name,
          onAction: (action) => _actions.run(action, record),
          onOpen: highlighted == null ? null : _open,
          inPlace: !_search.active,
          here: _hereFor(record),
          strip: false,
          contents: highlighted != null,
        ),
      ),
    );
  }

  Widget _searchBar(Place place) => SearchBar(
    controller: _text,
    focusNode: _textFocus,
    hintText: place.container == null || _search.everywhere
        ? 'Search'
        : 'Search in ${place.container!.name}',
    leading: const Padding(
      padding: EdgeInsets.only(left: 8),
      child: Icon(Icons.search),
    ),
    textInputAction: TextInputAction.search,
    onChanged: _onText,
    onSubmitted: _submit,
    trailing: [
      ListenableBuilder(
        listenable: _text,
        builder: (context, _) => _text.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: 'Clear',
                icon: const Icon(Icons.close),
                onPressed: _clearSearch,
              ),
      ),
      _menu(place),
    ],
  );

  Widget _menu(Place place) => MenuAnchor(
    menuChildren: [
      if (hasKeyboard)
        MenuItemButton(
          leadingIcon: const Icon(Icons.keyboard_outlined),
          onPressed: _store.inventory == null ? null : _showCommands,
          child: const Text('Commands (?)'),
        ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.open_in_browser),
        onPressed: () =>
            _openSite(place.id == 0 ? const {} : {'r': '${place.id}'}),
        child: const Text('Open on the site'),
      ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.qr_code_2),
        onPressed: _store.inventory == null ? null : () => _printLabels(place),
        child: const Text('Print labels'),
      ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.settings_outlined),
        onPressed: _openSettings,
        child: const Text('Settings'),
      ),
      if (widget.session.token != null)
        MenuItemButton(
          leadingIcon: const Icon(Icons.logout),
          onPressed: () async {
            if (await _actions.canSignOut()) await widget.session.signOut();
          },
          child: Text(
            widget.session.username.isEmpty
                ? 'Sign out'
                : 'Sign out ${widget.session.username}',
          ),
        ),
    ],
    builder: (context, menu, _) => IconButton(
      tooltip: 'Menu',
      icon: const Icon(Icons.more_vert),
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );

  Widget _filters(Place place) {
    final k = _search.kinds;
    Widget chip(
      String label,
      String key,
      bool on,
      SearchKinds Function(bool) change,
    ) => FilterChip(
      label: Text(label),
      tooltip: hasKeyboard ? 'Key: $key' : null,
      selected: on,
      onSelected: (on) => _search.setKinds(change(on)),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        spacing: 8,
        children: [
          if (place.container != null)
            FilterChip(
              avatar: const Icon(Icons.public),
              label: const Text('Everywhere'),
              tooltip: hasKeyboard ? 'Key: G' : null,
              selected: _search.everywhere,
              onSelected: _search.setEverywhere,
            ),
          chip('Text', 'T', k.text, (on) => k.copyWith(text: on)),
          chip('Meaning', 'W', k.meaning, (on) => k.copyWith(meaning: on)),
          chip('Photos', 'I', k.photos, (on) => k.copyWith(photos: on)),
          chip(
            'AI suggestions',
            'S',
            k.suggestions,
            (on) => k.copyWith(suggestions: on),
          ),
        ],
      ),
    );
  }

  List<Widget> _notices(Place place) => [
    if (_store.error != null && _store.inventory != null)
      _Notice(
        Icons.cloud_off,
        'Can’t reach the server, so this may be out of date',
        actions: [('Retry', _store.reload)],
      ),
    ..._uploadNotices(),
    if (place.missing != null)
      _Notice(Icons.search_off, 'There is no record ${place.missing}'),
    if (_search.active && _search.byPhoto)
      _Notice(
        Icons.image_search,
        _like == null
            ? 'Items that look like your photo'
            : 'Items that look like ${_store.inventory![_like!]?.name ?? '#$_like'}',
        actions: [('Clear', _clearSearch)],
      ),
    if (_search.active && _search.textOnly)
      const _Notice(
        Icons.cloud_off,
        'Smart search is unavailable, so these are only text matches',
      )
    else if (_search.active && _search.partial)
      _Notice(Icons.hourglass_empty, switch (_search.indexing) {
        (:final done, :final total) when done < total =>
          'Still indexing ($done of $total), so some results may be missing',
        _ => 'Still indexing, so some results may be missing',
      })
    else if (_search.active && _store.indexerOffline)
      const _Notice(
        Icons.cloud_off,
        'The search indexer is offline, so some results may be missing',
      ),
  ];

  /// Of what failed to upload, or is uploading but isn't among what shows.
  Iterable<_Notice> _uploadNotices() {
    final failed = _store.uploads.failed.toList();
    if (failed.isNotEmpty) {
      return [
        _Notice(
          Icons.error_outline,
          failed.length == 1
              ? RecordActions.failure(failed.single)
              : 'Couldn’t add ${failed.length} things: ${failed.first.error}',
          actions: [
            ('Retry', _store.uploads.retry),
            ('More', () => _actions.showFailed(failed.first)),
          ],
        ),
      ];
    }
    final arriving = _arriving;
    final ids = {for (final r in _records) r.id};
    final elsewhere = _store.uploads.all
        .where((u) => !arriving.contains(u) && !ids.contains(u.record))
        .length;
    return [
      if (elsewhere > 0)
        _Notice(
          Icons.cloud_upload_outlined,
          elsewhere == 1 ? 'Uploading…' : 'Uploading… $elsewhere left',
        ),
    ];
  }

  Widget _body(Place place) {
    final inventory = _store.inventory;
    if (inventory == null) {
      return _store.error == null
          ? const Center(child: CircularProgressIndicator())
          : _Problem(
              'Couldn’t load the records.\n${_store.error}',
              onRetry: _store.reload,
            );
    }
    if (_search.active) {
      if (_search.running) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_search.error != null) {
        return _Problem('Search failed.\n${_search.error}');
      }
    }
    final records = _records;
    final arriving = _arriving;
    return RefreshIndicator(
      onRefresh: _store.reload,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth - 2 * _gap;
          final columns = math.max(2, width ~/ 220);
          final cell = (width - (columns - 1) * _gap) / columns;
          final height =
              cell * 0.7 +
              MediaQuery.textScalerOf(context).scale(RecordCard.textHeight);
          _columns = columns;
          _reveal(
            records,
            height + _gap,
            (arriving.length / columns).ceil() * (height + _gap),
          );
          final grid = SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: _gap,
            crossAxisSpacing: _gap,
            mainAxisExtent: height,
          );
          return Listener(
            onPointerMove: _onDragMove,
            onPointerUp: (_) => _onDragEnd(),
            onPointerCancel: (_) => _onDragEnd(),
            child: CustomScrollView(
              // Remembers how far down each list was, so each needs its own.
              key: PageStorageKey(_listKey),
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (arriving.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.all(_gap).copyWith(bottom: 0),
                    sliver: SliverGrid.builder(
                      itemCount: arriving.length,
                      gridDelegate: grid,
                      itemBuilder: (context, i) {
                        // The newest first, as the rest may not fit.
                        final u = arriving[arriving.length - 1 - i];
                        return UploadCard(
                          key: ObjectKey(u),
                          upload: u,
                          onTap: () => u.error == null
                              ? _actions.addPhotoTo(u)
                              : _actions.showFailed(u),
                        );
                      },
                    ),
                  ),
                if (records.isEmpty && arriving.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(_search.active ? 'No matches' : 'Empty'),
                    ),
                  ),
                SliverPadding(
                  // The last row can be scrolled clear of the floating buttons.
                  padding: const EdgeInsets.all(
                    _gap,
                  ).copyWith(bottom: _wide ? 88 : _gap),
                  sliver: SliverGrid.builder(
                    itemCount: records.length,
                    gridDelegate: grid,
                    itemBuilder: (context, i) {
                      final r = records[i];
                      final inside = inventory.childrenOf(r.id).length;
                      return MetaData(
                        key: ValueKey(r.id),
                        metaData: r,
                        child: RecordTarget(
                          id: r.id,
                          inventory: inventory,
                          onDrop: _actions.moveInto,
                          builder: (context, over) => RecordDrag(
                            record: r,
                            onDragStarted: () => _dragging = true,
                            child: RecordCard(
                              target: over || r.id == _dropOnto?.id,
                              record: r,
                              api: _store.api,
                              inside: inside,
                              path: _search.active
                                  ? pathOf(inventory.containersOf(r.id))
                                  : null,
                              selected: r.id == _cursor,
                              uploading: _store.uploads.isAddingTo(r.id),
                              suggested: _suggestions.nameFor(r),
                              suggesting: _suggestions.pending(r),
                              failed: _suggestions.failure(r) != null,
                              onTap: () => inside > 0
                                  ? _openContainer(r.id)
                                  : _showDetails(r),
                              onDetails: () => _showDetails(r),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Scrolls just enough to show the highlighted record, once each time that changes.
  void _reveal(List<Record> among, double row, double above) {
    if (_cursor == _shown) return;
    _shown = _cursor;
    final index = among.indexWhere((r) => r.id == _cursor);
    if (index < 0) return;
    final top = above + index ~/ _columns * row;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final position = _scroll.position;
      final to = position.pixels.clamp(
        // The gaps above and below it show too.
        math.min(top, top + row + _gap - position.viewportDimension),
        top,
      );
      _scroll.jumpTo(to.clamp(0.0, position.maxScrollExtent).toDouble());
    });
  }
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({
    required this.path,
    required this.inventory,
    required this.nameOf,
    required this.onOpen,
    required this.onDetails,
    required this.onDrop,
  });

  final List<Record> path;
  final String Function(Record) nameOf;
  final Inventory? inventory;
  final void Function(int id) onOpen;
  final void Function(Record) onDetails;
  final void Function(Record, int into) onDrop;

  @override
  Widget build(BuildContext context) {
    final here = Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                // The end is where you are.
                reverse: true,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    _crumb(
                      0,
                      'World',
                      here,
                      path.isEmpty ? null : () => onOpen(0),
                    ),
                    for (final (i, r) in path.indexed) ...[
                      const Icon(Icons.chevron_right, size: 18),
                      _crumb(
                        r.id,
                        nameOf(r),
                        here,
                        i == path.length - 1 ? null : () => onOpen(r.id),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (path.isNotEmpty)
            IconButton(
              tooltip: 'About ${nameOf(path.last)}',
              icon: const Icon(Icons.info_outline),
              onPressed: () => onDetails(path.last),
            ),
        ],
      ),
    );
  }

  Widget _crumb(int id, String name, Color color, VoidCallback? onPressed) {
    Widget button(BuildContext context, bool over) => TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 40),
        disabledForegroundColor: color,
        backgroundColor: over
            ? Theme.of(context).colorScheme.tertiaryContainer
            : null,
      ),
      child: Text(name),
    );
    return switch (inventory) {
      final inventory? => RecordTarget(
        id: id,
        inventory: inventory,
        onDrop: onDrop,
        builder: button,
      ),
      null => Builder(builder: (context) => button(context, false)),
    };
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.icon, this.text, {this.actions = const []});

  final IconData icon;
  final String text;
  final List<(String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) {
    final buttons = [
      for (final (label, onPressed) in actions)
        TextButton(onPressed: onPressed, child: Text(label)),
    ];
    // Several would leave the text little room on a phone.
    final under = buttons.length > 1;
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              children: [
                Icon(icon, size: 18),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    text,
                    maxLines: under ? 3 : null,
                    overflow: under ? TextOverflow.ellipsis : null,
                  ),
                ),
                if (!under) ...buttons,
              ],
            ),
            if (under) Wrap(children: buttons),
          ],
        ),
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem(this.text, {this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          Text(text, textAlign: TextAlign.center),
          if (onRetry != null)
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    ),
  );
}
