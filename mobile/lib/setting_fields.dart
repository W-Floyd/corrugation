import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'commands.dart';
import 'discard.dart';
import 'platform.dart';

typedef SettingField = ({
  String key,
  String label,
  String? help,

  /// The least it can be, for a number; null for text.
  int? least,

  /// Spaces at the ends matter.
  bool exact,
});

const searchFields = <SettingField>[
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

const visionModelKey = 'ollamaVisionModel';
const promptKey = 'ollamaSuggestPrompt';
const contentsPromptKey = 'ollamaContentsPrompt';
const formatsKey = 'enabledBarcodeFormats';

const suggestionFields = <SettingField>[
  (
    key: 'ollamaAddress',
    label: 'Ollama address',
    help: 'As the server reaches it',
    least: null,
    exact: false,
  ),
  (
    key: visionModelKey,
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
  (key: promptKey, label: 'Prompt', help: null, least: null, exact: false),
  (
    key: contentsPromptKey,
    label: 'Prompt for naming a box',
    help: 'The names of what is inside are added after it',
    least: null,
    exact: false,
  ),
];

const aiFields = [...searchFields, ...suggestionFields];

/// A page of settings with a Save button, which asks before losing changes.
class SettingsForm extends StatefulWidget {
  const SettingsForm({
    super.key,
    required this.title,
    required this.form,
    required this.changed,
    required this.busy,
    required this.onSave,
    required this.error,
    required this.children,
  });

  final String title;
  final GlobalKey<FormState> form;
  final bool changed;
  final bool busy;
  final VoidCallback onSave;
  final String? error;
  final List<Widget> children;

  @override
  State<SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<SettingsForm> {
  @override
  void dispose() {
    warnOnLeaving(this, false);
    super.dispose();
  }

  Future<void> _onBack() async {
    if (widget.busy) return;
    if (await confirmDiscard(context) && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    warnOnLeaving(this, widget.changed);
    final save = widget.changed && !widget.busy ? widget.onSave : null;
    return PopScope(
      canPop: !widget.changed && !widget.busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _onBack();
      },
      child: SaveKeys(
        onSave: save,
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.title),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: FilledButton(onPressed: save, child: const Text('Save')),
              ),
            ],
            bottom: widget.busy
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(4),
                    child: LinearProgressIndicator(),
                  )
                : null,
          ),
          body: AbsorbPointer(
            absorbing: widget.busy,
            child: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Form(
                    key: widget.form,
                    // Not a ListView, which drops, and so doesn't check, fields scrolled away.
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.error case final error?) Problem(error),
                          ...widget.children,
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
}

class SettingsHeading extends StatelessWidget {
  const SettingsHeading(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class Problem extends StatelessWidget {
  const Problem(this.text, {super.key, this.onRetry});
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        Text(
          text,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        if (onRetry != null)
          OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
      ],
    ),
  );
}

class SettingInput extends StatelessWidget {
  const SettingInput(
    this.field,
    this.text, {
    super.key,
    required this.blank,
    required this.clear,
    this.warning,
    this.models = const [],
  });

  final SettingField field;
  final TextEditingController text;

  /// What leaving it blank means.
  final String blank;

  /// What the button that blanks it says.
  final String clear;
  final String? warning;

  /// Offered to choose from.
  final List<String> models;

  @override
  Widget build(BuildContext context) {
    final long = field.key == promptKey || field.key == contentsPromptKey;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextFormField(
        controller: text,
        autocorrect: long,
        enableSuggestions: long,
        minLines: long ? 3 : 1,
        maxLines: long ? null : 1,
        keyboardType: field.least != null
            ? TextInputType.number
            : long
            ? TextInputType.multiline
            : null,
        inputFormatters: [
          if (field.least != null) ...[
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(9),
          ],
        ],
        validator: (v) => switch ((field.least, int.tryParse(v ?? ''))) {
          (final least?, final n?) when n < least => 'At least $least',
          _ => null,
        },
        decoration: InputDecoration(
          labelText: field.label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          hintText: blank,
          hintMaxLines: long ? 6 : 1,
          // By default it is hard to tell from something typed.
          hintStyle: TextStyle(
            color: Theme.of(context).hintColor,
            fontStyle: FontStyle.italic,
          ),
          helperText: warning ?? field.help,
          helperMaxLines: 3,
          border: const OutlineInputBorder(),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (text.text.isNotEmpty)
                IconButton(
                  tooltip: clear,
                  icon: const Icon(Icons.close),
                  onPressed: text.clear,
                ),
              if (models.isNotEmpty)
                PopupMenuButton<String>(
                  tooltip: 'Choose a model',
                  icon: const Icon(Icons.arrow_drop_down),
                  onSelected: (model) => text.text = model,
                  itemBuilder: (_) => [
                    for (final model in models)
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

/// Which kinds of code to read in photos.
class FormatChips extends StatelessWidget {
  const FormatChips({
    super.key,
    required this.names,
    required this.read,
    required this.none,
    required this.onChanged,
  });

  final Map<String, String> names;
  final Set<String> read;

  /// What reading none means.
  final String none;
  final void Function(Set<String>) onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final MapEntry(key: format, value: name) in names.entries)
            FilterChip(
              label: Text(name),
              selected: read.contains(format),
              onSelected: (on) =>
                  onChanged(on ? {...read, format} : read.difference({format})),
            ),
        ],
      ),
      if (read.isEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(none)),
    ],
  );
}
