import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'commands.dart';
import 'discard.dart';
import 'jobs_page.dart';
import 'platform.dart';
import 'record_store.dart';
import 'server_page.dart';
import 'session.dart';
import 'settings.dart';
import 'trials.dart';

typedef _Field = ({
  String key,
  String label,
  String? help,

  /// The least it can be, for a number; null for text.
  int? least,

  /// Spaces at the ends matter.
  bool exact,
});

const _searching = <_Field>[
  (
    key: 'infinityTextModel',
    label: 'Text model',
    help: 'Finds items by the meaning of their names and descriptions',
    least: null,
    exact: false,
  ),
  (
    key: 'infinityImageModel',
    label: 'Photo model',
    help: 'Finds items by what is in their photos',
    least: null,
    exact: false,
  ),
  (
    key: 'infinityTextQueryPrefix',
    label: 'Before each search',
    help: 'Added to what you search for; some text models need it',
    least: null,
    exact: true,
  ),
  (
    key: 'infinityTextDocumentPrefix',
    label: 'Before each item',
    help: 'Added to an item’s text; few text models need it',
    least: null,
    exact: true,
  ),
  (
    key: 'maximumEmbeddingDimensions',
    label: 'Most dimensions',
    help: 'Fewer take less space, but match less well',
    least: 1,
    exact: false,
  ),
];

const _visionModel = 'ollamaVisionModel';
const _prompt = 'ollamaSuggestPrompt';
const _formats = 'enabledBarcodeFormats';

const _suggesting = <_Field>[
  (
    key: 'ollamaAddress',
    label: 'Ollama address',
    help: 'As the server reaches it',
    least: null,
    exact: false,
  ),
  (
    key: _visionModel,
    label: 'Vision model',
    help: null,
    least: null,
    exact: false,
  ),
  (
    key: 'ollamaNumCtx',
    label: 'Context size',
    help: 'In tokens',
    least: 512,
    exact: false,
  ),
  (
    key: 'ollamaImageMaxDim',
    label: 'Largest photo side',
    help: 'In pixels; larger photos are shrunk first. 0 never shrinks',
    least: 0,
    exact: false,
  ),
  (key: _prompt, label: 'Prompt', help: null, least: null, exact: false),
];

const _fields = [..._searching, ..._suggesting];

/// The user's own settings, and the way to the server's address and the site's other settings.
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
  final _texts = {for (final f in _fields) f.key: TextEditingController()};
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
    _load();
  }

  @override
  void dispose() {
    warnOnLeaving(false);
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
      for (final f in _fields) {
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
      (config[_formats] as List?)?.cast<String>().toSet();

  Object? _valueOf(_Field f) {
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
    for (final f in _fields) f.key: _valueOf(f),
    _formats: _read?.toList(),
  }..removeWhere((_, value) => value == null);

  bool get _changed =>
      _server != null &&
      (_fields.any((f) => _valueOf(f) != _saved[f.key]) ||
          !setEquals(_read, _formatsIn(_saved)));

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final config = _config;
    if (await _run(() => _api.saveUserConfig(config), 'Saved')) {
      setState(() => _saved = config);
      for (final f in _fields) {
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

  Future<void> _onBack() async {
    if (_busy) return;
    if (await confirmDiscard(context) && mounted) Navigator.pop(context);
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

  @override
  Widget build(BuildContext context) {
    warnOnLeaving(_changed);
    return PopScope(
      canPop: !_changed && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _onBack();
      },
      child: SaveKeys(
        onSave: _changed && !_busy ? _save : null,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Settings'),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: FilledButton(
                  onPressed: _changed && !_busy ? _save : null,
                  child: const Text('Save'),
                ),
              ),
            ],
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
                  child: Form(
                    key: _form,
                    // Not a ListView, which drops, and so doesn't check, fields scrolled away.
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_error != null) _problem(_error!),
                          if (fixedServer == null)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.dns_outlined),
                              title: const Text('Server'),
                              subtitle: Text('${widget.session.address}'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _changeServer,
                            ),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.auto_awesome_outlined),
                            title: const Text('AI activity'),
                            subtitle: const Text(
                              'Progress of search indexing and suggestions',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => JobsPage(
                                  store: widget.store,
                                  admin: widget.session.admin,
                                ),
                              ),
                            ),
                          ),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.open_in_browser),
                            title: const Text('More on the site'),
                            subtitle: const Text(
                              'API keys, and for admins the server’s own '
                              'settings and users',
                            ),
                            onTap: () => openSite(
                              context,
                              widget.session,
                              path: '/settings',
                            ),
                          ),
                          if (hasLabelCamera && labelCameraOnTrial)
                            ValueListenableBuilder(
                              valueListenable: findOnTrial,
                              builder: (context, on, _) => SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                secondary: const Icon(Icons.view_in_ar),
                                title: const Text(
                                  'Find with camera (experimental)',
                                ),
                                subtitle: const Text(
                                  'Finds labelled boxes. Only on this device',
                                ),
                                value: on,
                                onChanged: setFindOnTrial,
                              ),
                            ),
                          if (_server case final server?)
                            ..._own(server)
                          else if (_loadError case final error?) ...[
                            const SizedBox(height: 16),
                            _problem('Couldn’t load your settings: $error'),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: OutlinedButton(
                                onPressed: _load,
                                child: const Text('Retry'),
                              ),
                            ),
                          ] else
                            const Padding(
                              padding: EdgeInsets.all(32),
                              child: Center(child: CircularProgressIndicator()),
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
    );
  }

  List<Widget> _own(Map<String, dynamic> server) => [
    _heading('Search'),
    const Text(
      'These are for your own items. The server’s setting, in italics, is used '
      'where you leave one blank.',
    ),
    for (final f in _searching) _input(f, server),
    const SizedBox(height: 16),
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _clearIndex,
        icon: const Icon(Icons.refresh),
        label: const Text('Rebuild search index'),
      ),
    ),
    _heading('AI suggestions'),
    for (final f in _suggesting) _input(f, server),
    if (_texts[_prompt]!.text.isEmpty && server[_prompt] is String)
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: () => _texts[_prompt]!.text = server[_prompt] as String,
          child: const Text('Start from the server’s prompt'),
        ),
      ),
    _heading('Codes in photos'),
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
      if (_read case final read?) ...[
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final MapEntry(key: format, value: name)
                in _formatNames.entries)
              FilterChip(
                label: Text(name),
                selected: read.contains(format),
                onSelected: (on) =>
                    setState(() => on ? read.add(format) : read.remove(format)),
              ),
          ],
        ),
        if (read.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Codes in your photos won’t be read.'),
          ),
      ],
    ];
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _problem(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  Widget _input(_Field f, Map<String, dynamic> server) {
    final text = _texts[f.key]!;
    final long = f.key == _prompt;
    final inherited = '${server[f.key] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextFormField(
        controller: text,
        autocorrect: long,
        enableSuggestions: long,
        minLines: long ? 3 : 1,
        maxLines: long ? null : 1,
        keyboardType: f.least != null
            ? TextInputType.number
            : long
            ? TextInputType.multiline
            : null,
        inputFormatters: [
          if (f.least != null) ...[
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(9),
          ],
        ],
        validator: (v) => switch ((f.least, int.tryParse(v ?? ''))) {
          (final least?, final n?) when n < least => 'At least $least',
          _ => null,
        },
        decoration: InputDecoration(
          labelText: f.label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          hintText: inherited.isEmpty ? 'Not set' : inherited,
          hintMaxLines: long ? 6 : 1,
          // By default it is hard to tell from something typed.
          hintStyle: TextStyle(
            color: Theme.of(context).hintColor,
            fontStyle: FontStyle.italic,
          ),
          helperText: f.help,
          helperMaxLines: 3,
          border: const OutlineInputBorder(),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (text.text.isNotEmpty)
                IconButton(
                  tooltip: 'Use the server’s',
                  icon: const Icon(Icons.close),
                  onPressed: text.clear,
                ),
              // They are the server's Ollama's, not those at another address.
              if (f.key == _visionModel &&
                  _models.isNotEmpty &&
                  _texts['ollamaAddress']!.text.trim().isEmpty)
                PopupMenuButton<String>(
                  tooltip: 'Choose a model',
                  icon: const Icon(Icons.arrow_drop_down),
                  onSelected: (model) => text.text = model,
                  itemBuilder: (_) => [
                    for (final model in _models)
                      PopupMenuItem(value: model, child: Text(model)),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
