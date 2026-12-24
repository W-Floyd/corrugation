import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'api.dart';
import 'app_router.dart';
import 'finder_page.dart';
import 'inventory.dart';
import 'labels_page.dart';
import 'place.dart';
import 'platform.dart';
import 'new_photo.dart';
import 'record_actions.dart';
import 'record_card.dart';
import 'record_details.dart';
import 'record_search.dart';
import 'record_store.dart';
import 'session.dart';
import 'settings.dart';
import 'settings_page.dart';
import 'suggestions.dart';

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

  late final _store = widget.store ?? RecordStore(widget.session.api);
  late final _search = RecordSearch(_store);
  late final _suggestions = Suggestions(_store);
  late final _actions = RecordActions(
    context,
    store: _store,
    router: _router,
    find: _find,
  );
  late final _changes = Listenable.merge([
    _store,
    _search,
    _suggestions,
    widget.router,
    widget.session,
  ]);
  late final AppLifecycleListener _lifecycle;

  late final _text = TextEditingController(text: _query);
  final _textFocus = FocusNode();
  Timer? _debounce;

  final _scroll = ScrollController();

  /// The selected record already scrolled to.
  int? _shown;

  AppRouter get _router => widget.router;
  String get _query => _router.query['q'] ?? '';

  Place get _place => switch (_store.inventory) {
    final inventory? => resolvePlace(_router.query, inventory),
    null => const Place(),
  };

  @override
  void initState() {
    super.initState();
    _router.addListener(_follow);
    _address = widget.session.address;
    widget.session.addListener(_followAddress);
    _store
      ..addListener(_follow)
      ..start();
    _lifecycle = AppLifecycleListener(onResume: _store.resume);
    _actions.recoverPhotos();
  }

  late Uri _address;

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
    _router.removeListener(_follow);
    widget.session.removeListener(_followAddress);
    _lifecycle.dispose();
    _search.dispose();
    _suggestions.dispose();
    _store.dispose();
    _text.dispose();
    _textFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the search in step with the link showing.
  void _follow() {
    if (_store.inventory == null) return;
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
    final link = await showRecordDetails(
      context,
      record: record,
      inventory: _store.inventory!,
      api: _store.api,
      suggestion: _suggestionFor(record),
      onAction: (action) => _actions.run(action, record),
    );
    if (link != null && mounted) _open(link);
  }

  Suggestion? _suggestionFor(Record r) =>
      r.blank && r.photos.isNotEmpty ? _suggestions[r.photos.first] : null;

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

  Future<void> _find([Record? target]) async {
    _textFocus.unfocus();
    final link = await Navigator.push<Query>(
      context,
      MaterialPageRoute(
        builder: (_) => FinderPage(
          settings: widget.settings,
          store: _store,
          target: target,
        ),
      ),
    );
    if (link != null && mounted) _open(link);
  }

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
        child: Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: _searchBar(place),
                ),
                if (_search.active && !_search.byPhoto) _filters(place),
                _Breadcrumbs(
                  path: [
                    if (place.container case final container?) ...[
                      ..._store.inventory!.containersOf(container.id),
                      container,
                    ],
                  ],
                  onOpen: _openContainer,
                  onDetails: _showDetails,
                ),
                ..._notices(place),
                Expanded(child: _body(place)),
              ],
            ),
          ),
          floatingActionButton: canFindByCamera
              ? FloatingActionButton.extended(
                  onPressed: _find,
                  icon: const Icon(Icons.view_in_ar),
                  label: const Text('Find'),
                )
              : null,
          floatingActionButtonLocation:
              FloatingActionButtonLocation.endContained,
          bottomNavigationBar: _store.inventory == null
              ? null
              : BottomAppBar(
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'New item',
                        icon: const Icon(Icons.add),
                        onPressed: () => _actions.add(place.id),
                      ),
                      if (canTakePhoto)
                        IconButton(
                          tooltip: 'New item from a photo',
                          icon: const Icon(Icons.add_a_photo_outlined),
                          onPressed: () => _actions.addFromPhoto(place.id),
                        ),
                      IconButton(
                        tooltip: 'Search by photo',
                        icon: const Icon(Icons.image_search),
                        onPressed: _actions.searchByPhoto,
                      ),
                    ],
                  ),
                ),
        ),
      );
    },
  );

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
        leadingIcon: const Icon(Icons.tune),
        onPressed: () => _openSite(const {}, path: '/settings'),
        child: const Text('Site settings'),
      ),
      if (fixedServer == null)
        MenuItemButton(
          leadingIcon: const Icon(Icons.dns_outlined),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => SettingsPage(
                current: widget.settings,
                address: widget.session.address,
                onSave: widget.onSettings,
              ),
            ),
          ),
          child: const Text('Server'),
        ),
      if (widget.session.token != null)
        MenuItemButton(
          leadingIcon: const Icon(Icons.logout),
          onPressed: widget.session.signOut,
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
    Widget chip(String label, bool on, SearchKinds Function(bool) change) =>
        FilterChip(
          label: Text(label),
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
              selected: _search.everywhere,
              onSelected: _search.setEverywhere,
            ),
          chip('Text', k.text, (on) => k.copyWith(text: on)),
          chip('Meaning', k.meaning, (on) => k.copyWith(meaning: on)),
          chip('Photos', k.photos, (on) => k.copyWith(photos: on)),
          chip(
            'AI suggestions',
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
        action: ('Retry', _store.reload),
      ),
    if (place.missing != null)
      _Notice(Icons.search_off, 'There is no record ${place.missing}'),
    if (_search.active && _search.byPhoto)
      _Notice(
        Icons.image_search,
        _like == null
            ? 'Items that look like your photo'
            : 'Items that look like ${_store.inventory![_like!]?.name ?? '#$_like'}',
        action: ('Clear', _clearSearch),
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
    final records = _search.active
        ? _search.results
        : inventory.childrenOf(place.id);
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
          _scrollTo(place.selected, records, columns, height + _gap);
          return CustomScrollView(
            // Remembers how far down each list was, so each needs its own.
            key: PageStorageKey((
              place.id,
              _query,
              _router.query['like'],
              _router.query['photo'],
              _search.active ? (_search.kinds, _search.everywhere) : null,
            )),
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (records.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text(_search.active ? 'No matches' : 'Empty'),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.all(_gap),
                sliver: SliverGrid.builder(
                  itemCount: records.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: _gap,
                    crossAxisSpacing: _gap,
                    mainAxisExtent: height,
                  ),
                  itemBuilder: (context, i) {
                    final r = records[i];
                    final inside = inventory.childrenOf(r.id).length;
                    return RecordCard(
                      key: ValueKey(r.id),
                      record: r,
                      api: _store.api,
                      inside: inside,
                      path: _search.active
                          ? pathOf(inventory.containersOf(r.id))
                          : null,
                      selected: r.id == place.selected?.id,
                      suggested: switch (_suggestionFor(r)?.title) {
                        final title? when title.isNotEmpty => title,
                        _ => null,
                      },
                      suggesting:
                          r.blank &&
                          r.photos.isNotEmpty &&
                          _suggestions.pending(r.photos.first),
                      onTap: () =>
                          inside > 0 ? _openContainer(r.id) : _showDetails(r),
                      onDetails: () => _showDetails(r),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Brings [selected] into view, once each time one is picked out.
  void _scrollTo(
    Record? selected,
    List<Record> among,
    int columns,
    double row,
  ) {
    if (selected?.id == _shown) return;
    _shown = selected?.id;
    if (selected == null) return;
    final index = among.indexWhere((r) => r.id == selected.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients || index < 0) return;
      final position = _scroll.position;
      _scroll.jumpTo(
        math.min(index ~/ columns * row, position.maxScrollExtent),
      );
    });
  }
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({
    required this.path,
    required this.onOpen,
    required this.onDetails,
  });

  final List<Record> path;
  final void Function(int id) onOpen;
  final void Function(Record) onDetails;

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
                      'World',
                      here,
                      path.isEmpty ? null : () => onOpen(0),
                    ),
                    for (final (i, r) in path.indexed) ...[
                      const Icon(Icons.chevron_right, size: 18),
                      _crumb(
                        r.name,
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
              tooltip: 'About ${path.last.name}',
              icon: const Icon(Icons.info_outline),
              onPressed: () => onDetails(path.last),
            ),
        ],
      ),
    );
  }

  Widget _crumb(String name, Color color, VoidCallback? onPressed) =>
      TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 40),
          disabledForegroundColor: color,
        ),
        child: Text(name),
      );
}

class _Notice extends StatelessWidget {
  const _Notice(this.icon, this.text, {this.action});

  final IconData icon;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.secondaryContainer,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
          if (action case (final label, final onPressed)?)
            TextButton(onPressed: onPressed, child: Text(label)),
        ],
      ),
    ),
  );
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
