import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'camera_controls.dart';
import 'inventory.dart';
import 'label_camera.dart';
import 'label_link.dart';
import 'label_pick.dart';
import 'new_photo.dart';
import 'record_store.dart';
import 'settings.dart';
import 'uploads.dart';

/// A camera that stays open to photograph one new item after another, and scan their labels.
///
/// Needs the camera permission first. Pops with true to use the system's camera instead.
class CapturePage extends StatefulWidget {
  const CapturePage({
    super.key,
    required this.settings,
    required this.store,
    required this.parent,
    required this.place,
    required this.onItem,
  });

  final Settings settings;
  final RecordStore store;

  /// Where the items go; 0 is the top level.
  final int parent;

  /// What [parent] is called.
  final String place;

  /// Told of each item once there is nothing more to add to it.
  final void Function(Upload) onItem;

  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  final _camera = LabelCameraController();
  String? _cameraError;

  Uploads get _uploads => widget.store.uploads;

  /// The item last photographed, held as there may be more to come.
  Upload? _item;

  /// How many came before [_item].
  int _finished = 0;

  /// Whether a photo is being taken, and of what.
  ({bool next})? _taking;

  /// The label in view: its number or, if it can't be used, why.
  ({String? ref, String? why})? _label;
  Timer? _labelGone;

  /// Reading misses the odd frame.
  static const _hold = Duration(milliseconds: 1500);

  Size _view = Size.zero;
  double _zoomStart = 1;
  ({Offset at, Key key})? _focus;

  @override
  void dispose() {
    _labelGone?.cancel();
    _camera.dispose();
    // Not now, as what listens can't be rebuilt while this is being taken down.
    if (_item != null) scheduleMicrotask(_finish);
    super.dispose();
  }

  /// Has the current item sent.
  void _finish() {
    final item = _item;
    if (item == null) return;
    _item = null;
    _finished++;
    _uploads.release(item);
    widget.onItem(item);
  }

  Future<void> _take({required bool next}) async {
    if (_taking != null) return;
    HapticFeedback.mediumImpact();
    setState(() => _taking = (next: next));
    try {
      final photo = NewPhoto(
        await _camera.take(),
        'photo-${DateTime.now().millisecondsSinceEpoch}.jpg',
        type: 'image/jpeg',
      );
      if (next) _finish();
      final item = _item;
      if (item == null || !_uploads.addTo(item, [photo])) {
        _item = _uploads.add(RecordFields(parentId: widget.parent), [
          photo,
        ], held: true);
      }
    } catch (e) {
      if (mounted) {
        final why = e is PlatformException ? e.message : e;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('Couldn’t take a photo: $why')),
          );
      }
    }
    if (mounted) setState(() => _taking = null);
  }

  void _drop() {
    final item = _item!;
    _uploads.dropPhoto(item);
    setState(() {
      if (!_uploads.all.contains(item)) _item = null;
    });
  }

  void _number(String ref) {
    HapticFeedback.selectionClick();
    _uploads.number(_item!, ref);
    _forgetLabel();
  }

  void _forgetLabel() {
    _labelGone?.cancel();
    if (mounted) setState(() => _label = null);
  }

  void _onFrame(ScannedFrame frame) {
    final label = _item == null ? null : _labelIn(frame);
    if (label == null) return;
    _labelGone?.cancel();
    _labelGone = Timer(_hold, _forgetLabel);
    if (label != _label) setState(() => _label = label);
  }

  /// The one nearest the middle, of those that can be used if any can.
  ({String? ref, String? why})? _labelIn(ScannedFrame frame) {
    final inventory = widget.store.inventory;
    if (inventory == null) return null;
    final middle = frame.size.center(Offset.zero);
    double off(ScannedCode code) =>
        (code.corners.reduce((a, b) => a + b) / code.corners.length.toDouble() -
                middle)
            .distance;
    final sites = widget.settings.labelSites;
    final own = normalizeRef(_item!.fields!.ref);
    final taken = {
      for (final r in _uploads.refs(except: _item)) normalizeRef(r),
    };
    ({String? ref, String? why})? unusable;
    for (final code
        in frame.codes.where((c) => c.corners.isNotEmpty).toList()
          ..sort((a, b) => off(a).compareTo(off(b)))) {
      final link = parseLabelLink(code.text, sites);
      if (link == null || (link.ref != null && link.ref == own)) continue;
      if (taken.contains(link.ref)) {
        unusable ??= (ref: null, why: '$link is on another new item already');
        continue;
      }
      final (:value, :why) = LabelPick.number(
        null,
      ).choose(inventory, link, inventory.resolve(link));
      if (value != null) return (ref: value as String, why: null);
      unusable ??= (ref: null, why: why);
    }
    return unusable;
  }

  void _onTap(TapUpDetails details) {
    final at = details.localPosition;
    _camera.focus(Offset(at.dx / _view.width, at.dy / _view.height));
    setState(() => _focus = (at: at, key: UniqueKey()));
  }

  @override
  Widget build(BuildContext context) {
    final upright = MediaQuery.orientationOf(context) == Orientation.portrait;
    return Theme(
      data: ThemeData(
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(
          seedColor: Theme.of(context).colorScheme.primary,
          brightness: Brightness.dark,
        ),
      ),
      child: PopScope(
        // It would be lost.
        canPop: _taking == null,
        onPopInvokedWithResult: (popped, _) {
          if (popped) _finish();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Flex(
              direction: upright ? Axis.vertical : Axis.horizontal,
              children: [
                Expanded(
                  child: Column(
                    children: [
                      _bar(),
                      Expanded(
                        child: _cameraError == null
                            ? Stack(
                                alignment: Alignment.bottomCenter,
                                children: [
                                  Center(
                                    child: AspectRatio(
                                      // All that will be in the photo.
                                      aspectRatio: upright ? 3 / 4 : 4 / 3,
                                      child: _picture(),
                                    ),
                                  ),
                                  _overPicture(),
                                ],
                              )
                            : _problem(_cameraError!),
                      ),
                    ],
                  ),
                ),
                if (_cameraError == null)
                  SizedBox(
                    width: upright ? null : 260,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: SingleChildScrollView(
                        child: Builder(builder: _controls),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bar() => Row(
    children: [
      TextButton(
        onPressed: () => Navigator.maybePop(context),
        child: const Text('Done'),
      ),
      Expanded(
        child: Text(
          'New items in ${widget.place}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 64),
        child: TorchButton(_camera),
      ),
    ],
  );

  Widget _problem(String problem) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        spacing: 16,
        children: [
          Text(problem, textAlign: TextAlign.center),
          FilledButton(
            onPressed: () => setState(() => _cameraError = null),
            child: const Text('Retry'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Use the camera app'),
          ),
        ],
      ),
    ),
  );

  Widget _picture() => Stack(
    fit: StackFit.expand,
    children: [
      LayoutBuilder(
        builder: (context, constraints) {
          _view = constraints.biggest;
          return GestureDetector(
            // The camera view ignores touches, so claim them here.
            behavior: HitTestBehavior.opaque,
            onTapUp: _onTap,
            onScaleStart: (_) => _zoomStart = _camera.zoom.value,
            onScaleUpdate: (d) {
              if (d.pointerCount < 2) return;
              _camera.setZoom(_zoomStart * d.scale);
            },
            child: LabelCamera(
              controller: _camera,
              photos: true,
              onFrame: _onFrame,
              onError: (e) => setState(() => _cameraError = e),
            ),
          );
        },
      ),
      if (_focus case (:final at, :final key)) FocusRing(key: key, at: at),
    ],
  );

  Widget _overPicture() => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [ZoomReset(_camera), if (_item != null) ?_labelChip()],
    ),
  );

  Widget? _labelChip() => switch (_label) {
    (:final ref?, why: _) => FilledButton.icon(
      onPressed: () => _number(ref),
      icon: const Icon(Icons.qr_code),
      label: Text('Use $ref'),
    ),
    (ref: _, :final why?) => Chip(label: Text(why)),
    _ => null,
  };

  Widget _controls(BuildContext context) {
    final item = _item;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: item == null
              ? Center(
                  child: Text(
                    _finished == 0
                        ? 'Photograph the first item'
                        : _added(_finished),
                  ),
                )
              : _current(item, Theme.of(context).textTheme.bodySmall),
        ),
        Row(
          spacing: 12,
          children: item == null
              ? [_shutter('Take photo', next: false, main: true)]
              : [
                  _shutter('Same item', next: false, main: false),
                  _shutter('Next item', next: true, main: true),
                ],
        ),
      ],
    );
  }

  static String _added(int count) =>
      count == 1 ? '1 item added' : '$count items added';

  Widget _current(Upload item, TextStyle? small) => Row(
    spacing: 12,
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(
          item.photos.last.bytes,
          width: 56,
          height: 56,
          fit: BoxFit.cover,
          cacheWidth: 200,
          gaplessPlayback: true,
          semanticLabel: 'The last photo taken',
          errorBuilder: (_, _, _) => const SizedBox.square(
            dimension: 56,
            child: Icon(Icons.image_outlined),
          ),
        ),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (item.name.isNotEmpty) item.name,
                switch (item.photos.length) {
                  1 => '1 photo',
                  final count => '$count photos',
                },
              ].join(' · '),
            ),
            Text(
              [
                if (_finished > 0) _added(_finished),
                if (item.name.isEmpty) 'Point at its label to number it',
              ].join(' · '),
              style: small,
            ),
          ],
        ),
      ),
      IconButton(
        tooltip: 'Remove the last photo',
        icon: const Icon(Icons.undo),
        onPressed: _taking == null ? _drop : null,
      ),
    ],
  );

  Widget _shutter(String text, {required bool next, required bool main}) {
    final busy = _taking?.next == next;
    final icon = busy
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.photo_camera);
    final onPressed = _taking == null ? () => _take(next: next) : null;
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(64)),
    );
    return Expanded(
      child: main
          ? FilledButton.icon(
              style: style,
              onPressed: onPressed,
              icon: icon,
              label: Text(text),
            )
          : FilledButton.tonalIcon(
              style: style,
              onPressed: onPressed,
              icon: icon,
              label: Text(text),
            ),
    );
  }
}
