import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'api_keys_page.dart';
import 'jobs_page.dart';
import 'platform.dart';
import 'record_store.dart';
import 'server_page.dart';
import 'server_settings_page.dart';
import 'session.dart';
import 'setting_fields.dart';
import 'settings.dart';
import 'trials.dart';
import 'users_page.dart';

/// The user's own settings, and the way to the rest.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.onSettings,
    required this.session,
    required this.store,
  });

  final Settings settings;
  final Future<void> Function(Settings) onSettings;
  final Session session;
  final RecordStore store;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _form = GlobalKey<FormState>();
  final _texts = {for (final f in aiFields) f.key: TextEditingController()};
  late Settings _settings = widget.settings;

  Map<String, dynamic>? _server;
  Map<String, dynamic> _saved = const {};
  Map<String, String> _formatNames = const {};
  List<String> _models = const [];

  /// Null to go by the server's.
  Set<String>? _read;

  String? _loadError;
  String? _error;
  bool _busy = false;

  Api get _api => widget.session.api;

  @override
  void initState() {
    super.initState();
    for (final text in _texts.values) {
      text.addListener(_update);
    }
    widget.session.addListener(_update);
    widget.session.identify();
    _load();
  }

  @override
  void dispose() {
    widget.session.removeListener(_update);
    for (final text in _texts.values) {
      text.dispose();
    }
    super.dispose();
  }

  void _update() => setState(() {});

  Future<void> _load() async {
    setState(() => _loadError = null);
    _loadModels();
    try {
      final (server, saved, formats) = await (
        _api.serverConfig(),
        _api.userConfig(),
        _api.codeFormats(),
      ).wait;
      if (!mounted) return;
      // As on the site, where blank always means the server's.
      saved.removeWhere((_, value) => value == '');
      for (final f in aiFields) {
        _texts[f.key]!.text = '${saved[f.key] ?? ''}';
      }
      setState(() {
        _server = server;
        _saved = saved;
        _formatNames = formats;
        _read = _formatsIn(saved);
      });
    } on ParallelWaitError<
      Object?,
      (AsyncError?, AsyncError?, AsyncError?)
    > catch (e) {
      final (a, b, c) = e.errors;
      if (mounted) setState(() => _loadError = '${(a ?? b ?? c)?.error}');
    }
  }

  Future<void> _loadModels() async {
    try {
      final models = await _api.aiModels();
      if (mounted) setState(() => _models = models);
    } catch (_) {
      // Only saves typing.
    }
  }

  static Set<String>? _formatsIn(Map<String, dynamic> config) =>
      (config[formatsKey] as List?)?.cast<String>().toSet();

  Object? _valueOf(SettingField f) {
    final text = _texts[f.key]!.text;
    // Untouched, so stays even if the same as the server's now.
    if (text == '${_saved[f.key] ?? ''}') return _saved[f.key];
    if (text.trim().isEmpty && !(f.exact && text.isNotEmpty)) return null;
    final value = f.least != null
        ? int.tryParse(text)
        : f.exact
        ? text
        : text.trim();
    return value == _server?[f.key] ? null : value;
  }

  Map<String, Object?> get _config => {
    ..._saved,
    for (final f in aiFields) f.key: _valueOf(f),
    formatsKey: _read?.toList(),
  }..removeWhere((_, value) => value == null);

  bool get _changed =>
      _server != null &&
      (aiFields.any((f) => _valueOf(f) != _saved[f.key]) ||
          !setEquals(_read, _formatsIn(_saved)));

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final config = _config;
    if (await _run(() => _api.saveUserConfig(config), 'Saved')) {
      setState(() => _saved = config);
      for (final f in aiFields) {
        _texts[f.key]!.text = '${config[f.key] ?? ''}';
      }
    }
  }

  Future<void> _clearIndex() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rebuild the search index?'),
        content: const Text(
          'Until the server has gone through your items again, which starts '
          'with your next search, searches by meaning and by photo miss some.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Rebuild'),
          ),
        ],
      ),
    );
    if (sure == true) await _run(_api.clearIndex, 'Search index cleared');
  }

  /// Whether it worked, and this page is still open.
  Future<bool> _run(Future<void> Function() action, String done) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
      return true;
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeServer() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ServerPage(
          current: _settings,
          address: widget.session.address,
          onSave: (settings) async {
            await widget.onSettings(settings);
            if (mounted) setState(() => _settings = settings);
          },
        ),
      ),
    );
    // These settings were the other server's.
    if (mounted && _settings.server != widget.settings.server) {
      Navigator.pop(context);
    }
  }

  /// The page may show what the server's settings were.
  Future<void> _changeServerSettings() async {
    await _go(ServerSettingsPage(store: widget.store));
    try {
      final server = await _api.serverConfig();
      if (mounted && _server != null) setState(() => _server = server);
    } catch (_) {
      // Only what is used for want of the user's own.
    }
  }

  Future<void> _go(Widget page) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

  Widget _link(IconData icon, String title, String what, VoidCallback onTap) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(what),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) => SettingsForm(
    title: 'Settings',
    form: _form,
    changed: _changed,
    busy: _busy,
    onSave: _save,
    error: _error,
    children: [
      if (fixedServer == null)
        _link(
          Icons.dns_outlined,
          'Server',
          '${widget.session.address}',
          _changeServer,
        ),
      _link(
        Icons.auto_awesome_outlined,
        'AI activity',
        'Progress of search indexing and suggestions',
        () => _go(JobsPage(store: widget.store, admin: widget.session.admin)),
      ),
      // They need someone to belong to.
      if (widget.session.token != null)
        _link(
          Icons.key_outlined,
          'API keys',
          'Let scripts and other programs in as you',
          () => _go(ApiKeysPage(api: _api, server: widget.session.server)),
        ),
      if (widget.session.admin) ...[
        _link(
          Icons.admin_panel_settings_outlined,
          'Server settings',
          'For everyone, and catching up on AI work',
          _changeServerSettings,
        ),
        _link(
          Icons.people_outline,
          'Users',
          'Who is an admin',
          () => _go(UsersPage(api: _api, me: widget.session.username)),
        ),
      ],
      if (hasLabelCamera && labelCameraOnTrial)
        ValueListenableBuilder(
          valueListenable: findOnTrial,
          builder: (context, on, _) => SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.view_in_ar),
            title: const Text('Find with camera (experimental)'),
            subtitle: const Text('Finds labelled boxes. Only on this device'),
            value: on,
            onChanged: setFindOnTrial,
          ),
        ),
      if (_server case final server?)
        ..._own(server)
      else if (_loadError case final error?) ...[
        const SizedBox(height: 16),
        Problem('Couldn’t load your settings: $error', onRetry: _load),
      ] else
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
    ],
  );

  List<Widget> _own(Map<String, dynamic> server) => [
    const SettingsHeading('Search'),
    const Text(
      'These are for your own items. The server’s setting, in italics, is used '
      'where you leave one blank.',
    ),
    for (final f in searchFields) _input(f, server),
    const SizedBox(height: 16),
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _clearIndex,
        icon: const Icon(Icons.refresh),
        label: const Text('Rebuild search index'),
      ),
    ),
    const SettingsHeading('AI suggestions'),
    for (final f in suggestionFields) ...[
      _input(f, server),
      if (f.key case promptKey || contentsPromptKey
          when _texts[f.key]!.text.isEmpty && server[f.key] is String)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => _texts[f.key]!.text = server[f.key] as String,
            child: const Text('Start from the server’s prompt'),
          ),
        ),
    ],
    const SettingsHeading('Codes in photos'),
    ..._codes(_formatsIn(server) ?? const {}),
  ];

  List<Widget> _codes(Set<String> server) {
    String names(Set<String> formats) => formats.isEmpty
        ? 'None'
        : formats.map((f) => _formatNames[f] ?? f).join(', ');
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Read the kinds the server does'),
        subtitle: Text(names(server)),
        value: _read == null,
        onChanged: (on) => setState(() => _read = on ? null : {...server}),
      ),
      if (_read case final read?)
        FormatChips(
          names: _formatNames,
          read: read,
          none: 'Codes in your photos won’t be read.',
          onChanged: (read) => setState(() => _read = read),
        ),
    ];
  }

  Widget _input(SettingField f, Map<String, dynamic> server) {
    final inherited = '${server[f.key] ?? ''}';
    return SettingInput(
      f,
      _texts[f.key]!,
      blank: inherited.isEmpty ? 'Not set' : inherited,
      clear: 'Use the server’s',
      // They are the server's Ollama's, not those at another address.
      models:
          f.key == visionModelKey &&
              _texts['ollamaAddress']!.text.trim().isEmpty
          ? _models
          : const [],
    );
  }
}
