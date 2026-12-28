import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'inventory.dart';
import 'label_drawing.dart';
import 'label_list.dart';
import 'platform.dart';
import 'record_store.dart';

/// Prints sheets of labels: for boxes to come, or for what is in [container].
class LabelsPage extends StatefulWidget {
  const LabelsPage({
    super.key,
    required this.store,
    required this.site,
    this.container,
  });

  final RecordStore store;

  /// Where the QR codes lead, unless changed.
  final Uri site;

  /// Null at the top level.
  final Record? container;

  @override
  State<LabelsPage> createState() => _LabelsPageState();
}

class _LabelsPageState extends State<LabelsPage> {
  final _first = TextEditingController();
  final _count = TextEditingController(text: '30');
  final _list = TextEditingController();
  final _copies = TextEditingController(text: '1');
  late final _site = TextEditingController(text: '${widget.site}');
  bool _names = false;
  bool _outline = false;

  LabelSheet? _sheet;

  /// Cells of the first sheet already used, from 1.
  final _used = <int>{};

  bool _making = false;
  String? _error;
  List<String> _warnings = const [];

  /// Null until drawn, or if it can't be.
  LabelPreview? _preview;
  String? _previewError;

  /// Which sheet to show, from 1.
  int _shown = 1;

  /// What the latest preview, drawn or on its way, is of.
  Object? _previewOf;
  Timer? _previewSoon;

  Inventory? get _inventory => widget.store.inventory;
  List<Label> get _labels => parseLabels(_list.text);
  int get _repeat => (int.tryParse(_copies.text) ?? 1).clamp(1, 100);

  @override
  void initState() {
    super.initState();
    for (final text in [_first, _count, _list, _copies, _site]) {
      text.addListener(_update);
    }
    widget.store.addListener(_update);
    _suggestFirst();
    _loadSheet();
  }

  @override
  void dispose() {
    _previewSoon?.cancel();
    widget.store.removeListener(_update);
    for (final text in [_first, _count, _list, _copies, _site]) {
      text.dispose();
    }
    super.dispose();
  }

  void _update() => _change(() {});

  void _change(VoidCallback change) {
    setState(change);
    final of = (
      _list.text,
      _site.text,
      _repeat,
      _outline,
      (_used.toList()..sort()).join(','),
      _shown,
    );
    if (of == _previewOf) return;
    _previewOf = of;
    _previewSoon?.cancel();
    _previewSoon = Timer(const Duration(milliseconds: 300), () => _draw(of));
  }

  Future<void> _draw(Object of) async {
    LabelPreview? preview;
    String? error;
    if (_labels.isNotEmpty && _used.length != _sheet?.cells) {
      try {
        preview = await widget.store.api.drawLabels(
          _labels,
          site: _site.text,
          repeat: _repeat,
          skip: _used,
          outline: _outline,
          sheet: _shown,
        );
      } on ApiException catch (e) {
        // An older server can't, but can still print.
        if (e.status != 404 && e.status != 405) error = '$e';
      } catch (e) {
        error = '$e';
      }
    }
    if (!mounted || of != _previewOf) return;
    setState(() {
      _preview = preview;
      _previewError = error;
      _warnings = preview?.warnings ?? const [];
    });
  }

  void _enlarge(LabelSheet sheet, LabelPreview preview) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(
              title: Text('Sheet ${preview.sheet} of ${preview.sheets}'),
            ),
            body: SizedBox.expand(
              child: InteractiveViewer(
                maxScale: 12,
                child: Center(
                  child: LabelPaper(page: sheet.page, drawing: preview.drawing),
                ),
              ),
            ),
          ),
        ),
      );

  Future<void> _loadSheet() async {
    try {
      final sheet = await widget.store.api.labelSheet();
      if (mounted) setState(() => _sheet = sheet);
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn’t load the sheet: $e');
    }
  }

  void _suggestFirst() => _first.text = nextInSeries([
    ...?_inventory?.insideOf(0).map((r) => r.ref ?? ''),
    ..._labels.map((l) => l.code),
  ]);

  void _add(Iterable<Label> labels) =>
      _list.text = addLabels(_list.text, labels);

  Future<void> _print() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _making = true;
      _error = null;
      _warnings = const [];
    });
    try {
      final (:pdf, :warnings) = await widget.store.api.renderLabels(
        _labels,
        site: _site.text,
        repeat: _repeat,
        skip: _used,
        outline: _outline,
      );
      if (!mounted) return;
      setState(() => _warnings = warnings);
      await printPdf(pdf, 'labels.pdf', size: _sheet!.page);
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn’t make the labels: $e');
    }
    if (mounted) setState(() => _making = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    final container = widget.container;
    final inside = _inventory?.childrenOf(container?.id ?? 0) ?? const [];
    final insideLabels = labelsFor(inside, names: _names)
      ..sort((a, b) => compareNatural(a.code, b.code));
    final itself = labelsFor([?container], names: _names);
    final run = runOfCodes(
      _first.text,
      (int.tryParse(_count.text) ?? 0).clamp(0, 3000),
    );
    final labels = _labels;
    final sheet = _sheet;
    final preview = _preview;
    final sheets = preview?.sheets ?? 1;
    final shown = preview?.sheet ?? 1;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(text, style: theme.textTheme.titleSmall),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Labels'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed:
                  _making ||
                      labels.isEmpty ||
                      sheet == null ||
                      _used.length == sheet.cells
                  ? null
                  : _print,
              child: Text(
                _making
                    ? 'Making…'
                    : kIsWeb
                    ? 'Download PDF'
                    : 'Print',
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                heading('New numbers'),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _first,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: 'First',
                          helperText: run.length > 1
                              ? '${run.first} to ${run.last}'
                              : null,
                          errorText: _first.text.isNotEmpty && run.isEmpty
                              ? int.tryParse(_count.text) == null
                                    ? 'How many?'
                                    : 'Must end in a number'
                              : null,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                    Expanded(child: _number(_count, 'How many', 4)),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: FilledButton.tonal(
                        onPressed: run.isEmpty
                            ? null
                            : () {
                                _add(run.map((c) => (code: c, text: null)));
                                _suggestFirst();
                              },
                        child: const Text('Add'),
                      ),
                    ),
                  ],
                ),
                heading('Existing items'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (itself.isNotEmpty)
                      FilledButton.tonal(
                        onPressed: () => _add(itself),
                        child: Text('Add ${container!.name}'),
                      ),
                    FilledButton.tonal(
                      onPressed: insideLabels.isEmpty
                          ? null
                          : () => _add(insideLabels),
                      child: Text(
                        'Add ${insideLabels.length} in '
                        '${container?.name ?? 'World'}',
                      ),
                    ),
                    FilterChip(
                      label: const Text('Print their names'),
                      selected: _names,
                      onSelected: (on) => setState(() => _names = on),
                    ),
                  ],
                ),
                if (insideLabels.length < inside.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${inside.length - insideLabels.length} without a '
                      'reference number can’t have a label',
                      style: small,
                    ),
                  ),
                heading('Labels (${labels.length})'),
                TextField(
                  controller: _list,
                  autocorrect: false,
                  enableSuggestions: false,
                  minLines: 4,
                  maxLines: 10,
                  decoration: const InputDecoration(
                    helperText:
                        'One a line. “BOX1 | Winter clothes” prints that name '
                        'in place of the number.',
                    helperMaxLines: 3,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _site,
                        autocorrect: false,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'Address in the QR codes',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    Expanded(child: _number(_copies, 'Copies of each', 3)),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Outline each label'),
                  subtitle: const Text('To test on plain paper'),
                  value: _outline,
                  onChanged: (on) => _change(() => _outline = on),
                ),
                for (final warning in _warnings.take(10))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: const Icon(Icons.warning_amber),
                    title: Text(warning),
                  ),
                if (_warnings.length > 10)
                  Text('And ${_warnings.length - 10} more like these'),
                if (sheet != null) ...[
                  Row(
                    children: [
                      Expanded(
                        child: heading(
                          sheets > 1 ? 'Sheet $shown of $sheets' : 'Sheet',
                        ),
                      ),
                      if (_used.isNotEmpty && shown == 1)
                        TextButton(
                          onPressed: () => _change(_used.clear),
                          child: const Text('Clear'),
                        ),
                      if (sheets > 1) ...[
                        IconButton(
                          tooltip: 'Previous sheet',
                          onPressed: shown > 1
                              ? () => _change(() => _shown = shown - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        IconButton(
                          tooltip: 'Next sheet',
                          onPressed: shown < sheets
                              ? () => _change(() => _shown = shown + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                      if (preview != null)
                        IconButton(
                          tooltip: 'Enlarge',
                          onPressed: () => _enlarge(sheet, preview),
                          icon: const Icon(Icons.zoom_in),
                        ),
                    ],
                  ),
                  if (_previewError != null)
                    Text(
                      'Couldn’t preview the labels: $_previewError',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  Text(
                    shown == 1
                        ? 'Tap or drag over labels already used'
                        : 'Labels already used are marked on the first sheet',
                    style: small,
                  ),
                  const SizedBox(height: 8),
                  SheetPicker(
                    sheet: sheet,
                    drawing: preview?.drawing,
                    used: shown == 1 ? _used : const {},
                    count: labels.length * _repeat,
                    onMark: shown == 1
                        ? (cell, used) => _change(
                            () => used ? _used.add(cell) : _used.remove(cell),
                          )
                        : null,
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  'Print at actual size (100%), not “fit to page”.',
                  style: small,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _number(TextEditingController text, String label, int digits) =>
      TextField(
        controller: text,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(digits),
        ],
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      );
}

/// A sheet with its labels, on which those already used are marked by tapping or dragging.
class SheetPicker extends StatefulWidget {
  const SheetPicker({
    super.key,
    required this.sheet,
    required this.used,
    required this.count,
    this.drawing,
    this.onMark,
  });

  final LabelSheet sheet;
  final Set<int> used;

  /// How many labels there are to print.
  final int count;

  /// Null while there is none, when the labels' places are numbered.
  final LabelDrawing? drawing;

  /// Null where labels can't be marked: only the first sheet is ever part used.
  final void Function(int cell, bool used)? onMark;

  @override
  State<SheetPicker> createState() => _SheetPickerState();
}

class _SheetPickerState extends State<SheetPicker> {
  /// What dragging does to each cell passed over: the same as to the first.
  bool _marking = false;

  LabelSheet get sheet => widget.sheet;

  /// [at] is in points from the first label's corner.
  int? _cellAt(Offset at) {
    final column = (at.dx / sheet.pitch.dx).floor();
    final row = (at.dy / sheet.pitch.dy).floor();
    if (column < 0 || row < 0 || column >= sheet.columns || row >= sheet.rows) {
      return null;
    }
    return sheet.cell(column, row);
  }

  @override
  Widget build(BuildContext context) {
    final onMark = widget.onMark;
    var left = widget.count;
    final filled = {
      for (var cell = 1; cell <= sheet.cells; cell++)
        if (!widget.used.contains(cell) && left-- > 0) cell,
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: LabelPaper(
          page: sheet.page,
          drawing: widget.drawing,
          child: onMark == null
              ? const SizedBox.expand()
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final scale = constraints.maxWidth / sheet.page.width;
                    final grid =
                        sheet.origin * scale &
                        Size(
                          (sheet.columns * sheet.pitch.dx - sheet.gap.dx) *
                              scale,
                          (sheet.rows * sheet.pitch.dy - sheet.gap.dy) * scale,
                        );
                    return Stack(
                      children: [
                        Positioned.fromRect(
                          rect: grid,
                          child: _marker(
                            onMark,
                            scale,
                            Stack(
                              children: [
                                for (var row = 0; row < sheet.rows; row++)
                                  for (var c = 0; c < sheet.columns; c++)
                                    Positioned.fromRect(
                                      rect:
                                          Offset(
                                                c * sheet.pitch.dx,
                                                row * sheet.pitch.dy,
                                              ) *
                                              scale &
                                          sheet.label * scale,
                                      child: _cell(
                                        sheet.cell(c, row),
                                        filled,
                                        scale,
                                        onMark,
                                      ),
                                    ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
      ),
    );
  }

  Widget _marker(
    void Function(int cell, bool used) onMark,
    double scale,
    Widget child,
  ) => RawGestureDetector(
    // Keeps a drag here from scrolling the page.
    gestures: {
      EagerGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
    },
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        final cell = _cellAt(e.localPosition / scale);
        if (cell == null) return;
        _marking = !widget.used.contains(cell);
        onMark(cell, _marking);
      },
      onPointerMove: (e) {
        final cell = _cellAt(e.localPosition / scale);
        if (cell != null) onMark(cell, _marking);
      },
      child: child,
    ),
  );

  /// In the colours of paper, whatever the theme.
  Widget _cell(
    int cell,
    Set<int> filled,
    double scale,
    void Function(int cell, bool used) onMark,
  ) {
    final used = widget.used.contains(cell);
    final toPrint = filled.contains(cell);
    return Semantics(
      label: 'Label $cell used',
      checked: used,
      excludeSemantics: true,
      onTap: () => onMark(cell, !used),
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: used ? Colors.grey.shade300 : null,
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(sheet.corner * scale),
        ),
        child: toPrint && widget.drawing != null
            ? null
            : Text(
                '$cell',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: 12,
                  color: toPrint ? Colors.black : Colors.grey.shade700,
                  decoration: used ? TextDecoration.lineThrough : null,
                ),
              ),
      ),
    );
  }
}
