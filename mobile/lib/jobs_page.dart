import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'inventory.dart';
import 'photo.dart';
import 'record_store.dart';

const _statuses = {
  'processing': 'Working on',
  'pending': 'Waiting',
  'failed': 'Failed',
  'done': 'Done',
};

/// What the server's AI is doing, and how far along it is.
class JobsPage extends StatefulWidget {
  const JobsPage({super.key, required this.store, this.admin = false});

  final RecordStore store;
  final bool admin;

  @override
  State<JobsPage> createState() => _JobsPageState();
}

/// Which jobs are showing.
typedef _View = ({JobKind kind, String? status, bool all, int limit});

class _JobsPageState extends State<JobsPage> {
  static const _page = 50;

  _View _view = (
    kind: JobKind.indexing,
    status: null,
    all: false,
    limit: _page,
  );

  /// Null until loaded.
  Map<String, int>? _counts;
  List<Job> _jobs = const [];
  int _total = 0;

  /// The most jobs left seen since there were last none, to measure progress by.
  int _most = 0;

  /// Why the server can't work on suggestions.
  String? _aiProblem;
  String? _error;

  bool _loading = false;
  bool _again = false;
  Timer? _soon;
  late final Timer _regularly;
  late final StreamSubscription<String> _events;

  Api get _api => widget.store.api;

  int get _left => (_counts?['processing'] ?? 0) + (_counts?['pending'] ?? 0);

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_update);
    _events = widget.store.events.listen((message) {
      if (message.contains('_progress:') || message.contains('_server_')) {
        _soon ??= Timer(const Duration(seconds: 1), () {
          _soon = null;
          _load();
        });
      }
    });
    // The server says when a job ends, but not when one is added, nor anything of other users'.
    _regularly = Timer.periodic(const Duration(seconds: 5), (_) => _load());
    _load();
    _checkAi();
  }

  @override
  void dispose() {
    widget.store.removeListener(_update);
    _events.cancel();
    _regularly.cancel();
    _soon?.cancel();
    super.dispose();
  }

  void _update() => setState(() {});

  Future<void> _checkAi() async {
    String? problem;
    try {
      await _api.aiModels();
    } catch (e) {
      problem = '$e';
    }
    if (mounted) setState(() => _aiProblem = problem);
  }

  void _show(_View view) {
    final other = view.kind != _view.kind || view.all != _view.all;
    setState(() {
      _view = view;
      if (other) {
        _counts = null;
        _most = 0;
      }
      if (other || view.limit == _page) _jobs = const [];
    });
    _load();
  }

  /// One at a time; asked for during another, it goes again after.
  Future<void> _load() async {
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    do {
      _again = false;
      final view = _view;
      String? problem;
      try {
        final (list, counts) = await (
          _api.jobs(
            view.kind,
            status: view.status,
            all: view.all,
            limit: view.limit,
          ),
          [
            for (final status in _statuses.keys)
              _api.jobs(view.kind, status: status, all: view.all, limit: 1),
          ].wait,
        ).wait;
        if (!mounted) return;
        if (view != _view) continue;
        _jobs = list.jobs;
        _total = list.total;
        _counts = {
          for (final (i, status) in _statuses.keys.indexed)
            status: counts[i].total,
        };
        _most = _left == 0
            ? 0
            : _left > _most
            ? _left
            : _most;
      } on ParallelWaitError<Object?, Object?> {
        problem = 'Couldn’t load the jobs';
      }
      if (!mounted) return;
      setState(() => _error = problem);
    } while (_again);
    _loading = false;
  }

  Future<void> _do(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('AI activity'), actions: [_menu()]),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                sliver: SliverToBoxAdapter(child: _summary()),
              ),
              if (_counts == null && _error == null)
                const SliverToBoxAdapter(
                  child: Center(child: CircularProgressIndicator()),
                ),
              SliverList.builder(
                itemCount: _jobs.length,
                itemBuilder: (_, i) => _job(_jobs[i]),
              ),
              if (_jobs.length < _total && _jobs.isNotEmpty)
                SliverToBoxAdapter(
                  child: TextButton(
                    onPressed: () => _show((
                      kind: _view.kind,
                      status: _view.status,
                      all: _view.all,
                      limit: _view.limit + _page,
                    )),
                    child: Text('Show more of $_total'),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _summary() {
    final counts = _counts;
    final kind = _view.kind;
    final problem =
        _error ??
        switch (kind) {
          JobKind.indexing when widget.store.indexerOffline =>
            'The search indexer is offline; jobs wait until it is back',
          JobKind.suggestions when _aiProblem != null =>
            'The AI isn’t answering: $_aiProblem',
          _ => null,
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<JobKind>(
          segments: const [
            ButtonSegment(value: JobKind.indexing, label: Text('Search index')),
            ButtonSegment(
              value: JobKind.suggestions,
              label: Text('Suggestions'),
            ),
          ],
          selected: {kind},
          onSelectionChanged: (chosen) => _show((
            kind: chosen.single,
            status: null,
            all: _view.all,
            limit: _page,
          )),
        ),
        const SizedBox(height: 16),
        if (problem != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              problem,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (counts != null) ...[
          Text(
            _left == 0
                ? 'Nothing left to do'
                : _most > _left
                ? '$_left of $_most to go'
                : '$_left to go',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_left > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(value: 1 - _left / _most),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final MapEntry(key: status, value: name)
                  in _statuses.entries)
                FilterChip(
                  label: Text('$name ${counts[status]}'),
                  selected: _view.status == status,
                  onSelected: (on) => _show((
                    kind: kind,
                    status: on ? status : null,
                    all: _view.all,
                    limit: _page,
                  )),
                ),
            ],
          ),
          if (widget.admin)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Everyone’s'),
              value: _view.all,
              onChanged: (all) => _show((
                kind: kind,
                status: _view.status,
                all: all,
                limit: _page,
              )),
            ),
        ],
      ],
    );
  }

  Widget _menu() => MenuAnchor(
    menuChildren: [
      for (final (status, label) in [
        ('pending', 'Cancel all waiting'),
        ('failed', 'Clear failed'),
        ('done', 'Clear done'),
      ])
        MenuItemButton(
          onPressed: (_counts?[status] ?? 0) == 0
              ? null
              : () => _do(
                  () => _api.clearJobs(_view.kind, status, all: _view.all),
                ),
          child: Text(_view.all ? '$label, everyone’s' : label),
        ),
      if (widget.admin)
        MenuItemButton(
          onPressed: () => _do(() => _api.resetJobs(_view.kind)),
          child: const Text('Restart stuck, everyone’s'),
        ),
    ],
    builder: (context, menu, _) => IconButton(
      tooltip: 'Menu',
      icon: const Icon(Icons.more_vert),
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );

  Widget _job(Job job) {
    final colors = Theme.of(context).colorScheme;
    final record = _recordOf(job);
    final photo = job.photo;
    return ListTile(
      key: ValueKey(job.id),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox.square(
          dimension: 48,
          // A photo of no known item may be gone.
          child: photo != null && record != null
              ? Photo(_api, photo)
              : Icon(photo == null ? Icons.notes : Icons.photo_outlined),
        ),
      ),
      title: Text(
        record?.name ??
            (job.record != null ? 'Item ${job.record}' : 'Photo $photo'),
      ),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: [
                _statuses[job.status] ?? job.status,
                if (job.took case final took?)
                  '${(took.inMilliseconds / 1000).toStringAsFixed(1)} s',
                job.model,
                if (_view.all && job.username.isNotEmpty) job.username,
              ].join(' · '),
            ),
            if (job.error.isNotEmpty)
              TextSpan(
                text: '\n${job.error}',
                style: TextStyle(color: colors.error),
              ),
          ],
        ),
      ),
      trailing: switch (job.status) {
        'processing' => const SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        'pending' => IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: () => _do(() => _api.cancelJob(_view.kind, job.id)),
        ),
        'failed' => Icon(Icons.error_outline, color: colors.error),
        _ => null,
      },
    );
  }

  Record? _recordOf(Job job) {
    final inventory = widget.store.inventory;
    if (inventory == null) return null;
    if (job.record case final id?) return inventory[id];
    return inventory.withPhoto(job.photo!);
  }
}
