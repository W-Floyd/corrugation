import 'package:flutter/material.dart';

import 'setting_fields.dart';

/// A page about what [load] gets, with what to do about it given to [build].
class ListPage<T> extends StatefulWidget {
  const ListPage({
    super.key,
    required this.title,
    required this.load,
    required this.build,
  });

  final String title;
  final Future<T> Function() load;

  /// Its `run` does something, says why if that fails, and loads again.
  final List<Widget> Function(
    BuildContext context,
    T loaded,
    Future<bool> Function(Future<void> Function()) run,
  )
  build;

  @override
  State<ListPage<T>> createState() => _ListPageState<T>();
}

class _ListPageState<T> extends State<ListPage<T>> {
  T? _loaded;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _run(() async {});
  }

  /// Whether it worked, and this page is still open.
  Future<bool> _run(Future<void> Function() action) async {
    if (_busy) return false;
    setState(() {
      _busy = true;
      _error = null;
    });
    var done = false;
    String? error;
    try {
      await action();
      done = true;
    } catch (e) {
      error = '$e';
    }
    try {
      final loaded = await widget.load();
      if (mounted) _loaded = loaded;
    } catch (e) {
      error ??= '$e';
    }
    if (!mounted) return false;
    setState(() {
      _busy = false;
      _error = error;
    });
    return done;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      bottom: _busy
          ? const PreferredSize(
              preferredSize: Size.fromHeight(4),
              child: LinearProgressIndicator(),
            )
          : null,
    ),
    body: AbsorbPointer(
      absorbing: _busy,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error case final error?)
                  Problem(error, onRetry: () => _run(() async {})),
                if (_loaded case final loaded?)
                  ...widget.build(context, loaded, _run),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
