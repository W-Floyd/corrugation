import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'record_store.dart';
import 'setting_fields.dart';

/// Settings its start-up options overwrite whenever the server starts, by what holds those.
const _options = {
  'infinityTextModel': 'envInfinityTextModel',
  'infinityImageModel': 'envInfinityImageModel',
  'infinityTextQueryPrefix': 'envInfinityQueryPrefix',
  'ollamaAddress': 'envOllamaAddress',
  visionModelKey: 'envOllamaVisionModel',
  'ollamaNumCtx': 'envOllamaNumCtx',
  'ollamaImageMaxDim': 'envOllamaImageMaxDim',
};

/// What leaving one blank means, if not some default.
const _blanks = {
  'infinityTextDocumentPrefix': 'Nothing',
  'maximumEmbeddingDimensions': 'As many as the model gives',
  'ollamaAddress': 'Not set',
};

const _onStart = {
  'backfillRecordEmbeddingsOnStart': 'Index items missing from search',
  'backfillArtifactEmbeddingsOnStart': 'Index photos missing from search',
  'backfillSuggestionsOnStart': 'Suggest text for photos without',
  'backfillLegacyEmbeddingsOnStart': 'Clear old-format index entries',
  'backfillArtifactOwnersOnStart': 'Give photos without an owner one',
};
const _logLevel = 'logLevel';
const _usernames = 'allowLocalUsernameLogin';

const _backfills = {
  Backfill.records: ('Items', 'missing from search'),
  Backfill.photos: ('Photos', 'missing from search'),
  Backfill.suggestions: ('Suggestions', 'photos without'),
  Backfill.oldIndex: ('Old index', 'old-format entries to clear'),
};

/// The settings everyone gets, and the AI work to catch up on. For admins.
class ServerSettingsPage extends StatefulWidget {
  const ServerSettingsPage({super.key, required this.store});

  final RecordStore store;

  @override
  State<ServerSettingsPage> createState() => _ServerSettingsPageState();
}

class _ServerSettingsPageState extends State<ServerSettingsPage> {
  final _form = GlobalKey<FormState>();
  final _texts = {for (final f in aiFields) f.key: TextEditingController()};
  final _download = TextEditingController();

  /// Null until loaded.
  Map<String, dynamic>? _saved;

  /// Switches and the log level, where changed.
  final _changes = <String, Object>{};
  Set<String> _read = const {};
  Map<String, String> _formatNames = const {};
  List<String> _models = const [];
  Map<Backfill, int>? _missing;

  String? _loadError;
  String? _error;
  bool _busy = false;

  /// The model the server is downloading, as far as this page knows.
  String? _downloading;
  late final StreamSubscription<String> _events;

  Api get _api => widget.store.api;

  @override
  void initState() {
    super.initState();
    for (final text in [..._texts.values, _download]) {
      text.addListener(_update);
    }
    _events = widget.store.events.listen(_onEvent);
    _load();
  }

  @override
  void dispose() {
    _events.cancel();
    for (final text in [..._texts.values, _download]) {
      text.dispose();
    }
    super.dispose();
  }

  void _update() => setState(() {});

  Future<void> _load() async {
    setState(() => _loadError = null);
    _loadModels();
    _count();
    try {
      final formats = await _api.codeFormats();
      final config = await _api.serverConfig();
      if (!mounted) return;
      _formatNames = formats;
      _fill(config);
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
    }
  }

  void _fill(Map<String, dynamic> config) => setState(() {
    _saved = config;
    _changes.clear();
    _read = _formatsIn(config);
    for (final f in aiFields) {
      _texts[f.key]!.text = '${config[f.key] ?? ''}';
    }
  });

  Future<void> _loadModels() async {
    try {
      final models = await _api.aiModels();
      if (mounted) setState(() => _models = models);
    } catch (_) {
      // Only saves typing.
    }
  }

  Future<void> _count() async {
    try {
      final missing = await _api.missing();
      if (mounted) setState(() => _missing = missing);
    } catch (_) {
      // They can be started without.
    }
  }

  void _onEvent(String message) {
    final (event, model) = switch (message.indexOf(':')) {
      -1 => (message, ''),
      final at => (message.substring(0, at), message.substring(at + 1)),
    };
    final done = event == 'ollama_pull_complete';
    if (!done && event != 'ollama_pull_failed') return;
    if (model == _downloading) setState(() => _downloading = null);
    _say(done ? 'Downloaded $model' : 'Couldn’t download $model');
    if (done) _loadModels();
  }

  static Set<String> _formatsIn(Map<String, dynamic> config) => {
    ...?(config[formatsKey] as List?)?.cast<String>(),
  };

  Object? _valueOf(SettingField f) {
    final text = _texts[f.key]!.text;
    if (f.least != null) {
      final n = int.tryParse(text);
      // The server takes 0 to mean its default, but for this one.
      return f.key == 'maximumEmbeddingDimensions' ? n : n ?? 0;
    }
    return f.exact ? text : text.trim();
  }

  /// Null means unset.
  Map<String, Object?> get _changed {
    final saved = _saved;
    if (saved == null) return const {};
    return {
      for (final f in aiFields)
        if (_texts[f.key]!.text != '${saved[f.key] ?? ''}') f.key: _valueOf(f),
      ..._changes,
      if (!setEquals(_read, _formatsIn(saved))) formatsKey: _read.toList(),
    };
  }

  void _change(String key, Object value) => setState(
    () => value == _saved![key] ? _changes.remove(key) : _changes[key] = value,
  );

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final changes = _changed;
    await _run(() async {
      await _api.saveServerConfig(changes);
      // Shows the defaults used for what was left blank.
      final config = await _api.serverConfig();
      if (mounted) _fill(config);
    }, 'Saved');
    _loadModels();
  }

  Future<void> _startDownload() async {
    final model = _download.text.trim();
    // Before asking, as the server may be done before it has answered.
    _downloading = model;
    if (await _run(() => _api.downloadModel(model), 'Downloading $model')) {
      _download.clear();
    } else if (mounted) {
      setState(() => _downloading = null);
    }
  }

  Future<void> _backfill(Backfill what) async {
    await _run(
      () => _api.backfill(what),
      what == Backfill.oldIndex
          ? 'Clearing old entries'
          : 'Started: see AI activity',
    );
    _count();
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
      _say(done);
      return true;
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) => SettingsForm(
    title: 'Server settings',
    form: _form,
    changed: _changed.isNotEmpty,
    busy: _busy,
    onSave: _save,
    error: _error,
    children: [
      if (_saved case final saved?)
        ..._settings(saved)
      else if (_loadError case final error?)
        Problem('Couldn’t load the settings: $error', onRetry: _load)
      else
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
    ],
  );

  List<Widget> _settings(Map<String, dynamic> saved) => [
    const Text(
      'These are for everyone who hasn’t set their own. Blank ones go back to '
      'the default, in italics.',
    ),
    const SettingsHeading('Search'),
    for (final f in searchFields) _input(f, saved),
    const SettingsHeading('AI suggestions'),
    for (final f in suggestionFields) _input(f, saved),
    const SizedBox(height: 16),
    TextField(
      controller: _download,
      enabled: _downloading == null,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: 'Download a model',
        hintText: 'llama3.2-vision',
        helperText: _downloading == null
            ? 'To the saved Ollama address, from Ollama’s library'
            : 'Downloading $_downloading, which can take a while',
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: 'Download',
          icon: const Icon(Icons.download),
          onPressed: _downloading != null || _download.text.trim().isEmpty
              ? null
              : _startDownload,
        ),
      ),
    ),
    const SettingsHeading('Codes in photos'),
    FormatChips(
      names: _formatNames,
      read: _read,
      none: 'Codes in photos won’t be read.',
      onChanged: (read) => setState(() => _read = read),
    ),
    const SettingsHeading('Catch up now'),
    for (final MapEntry(key: what, value: (title, left)) in _backfills.entries)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text('${_missing?[what] ?? '?'} $left'),
        trailing: OutlinedButton(
          onPressed: () => _backfill(what),
          child: const Text('Start'),
        ),
      ),
    const SettingsHeading('Whenever the server starts'),
    for (final MapEntry(:key, value: title) in _onStart.entries)
      _switch(key, title, saved),
    const SettingsHeading('Until the server next starts'),
    const Text('Then these go back to its start-up options.'),
    _switch(
      _usernames,
      'Sign in with just a username',
      saved,
      'For testing only: anyone could sign in as anyone',
    ),
    const SizedBox(height: 16),
    DropdownButtonFormField<String>(
      // It takes a new value only when new itself.
      key: ValueKey(saved),
      initialValue: saved[_logLevel] as String,
      decoration: const InputDecoration(
        labelText: 'Log',
        border: OutlineInputBorder(),
      ),
      items: [
        for (final level in {
          'silent',
          'error',
          'warn',
          'info',
          'debug',
          saved[_logLevel] as String,
        })
          DropdownMenuItem(value: level, child: Text(level)),
      ],
      onChanged: (level) => _change(_logLevel, level!),
    ),
  ];

  Widget _switch(
    String key,
    String title,
    Map<String, dynamic> saved, [
    String? help,
  ]) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: help == null ? null : Text(help),
    value: (_changes[key] ?? saved[key]) == true,
    onChanged: (on) => _change(key, on),
  );

  Widget _input(SettingField f, Map<String, dynamic> saved) {
    // Everyone's can't be told never to shrink: the server takes 0 for the default.
    final field = f.key != 'ollamaImageMaxDim'
        ? f
        : (
            key: f.key,
            label: f.label,
            help: 'In pixels; larger photos are shrunk first',
            least: 1,
            exact: f.exact,
          );
    final option = saved[_options[f.key]];
    final reverts =
        option != null &&
        option != '' &&
        option != 0 &&
        _texts[f.key]!.text != '$option';
    return SettingInput(
      field,
      _texts[f.key]!,
      blank: _blanks[f.key] ?? 'Default',
      clear: 'Clear',
      warning: reverts
          ? 'Goes back to $option when the server next starts, by its start-up '
                'options'
          : null,
      models:
          f.key == visionModelKey &&
              _texts['ollamaAddress']!.text == '${saved['ollamaAddress'] ?? ''}'
          ? _models
          : const [],
    );
  }
}
