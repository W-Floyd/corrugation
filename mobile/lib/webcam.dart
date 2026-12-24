import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'commands.dart';
import 'new_photo.dart';

/// A camera, where the system has no app of its own to take photos with.
abstract interface class Webcam {
  /// Known once [open].
  List<({String id, String name})> get all;

  /// Which of [all] is open.
  String? get chosen;

  /// Opens the one with [id], or else the one last used. Throws a [WebcamException].
  Future<void> open([String? id]);

  /// What it sees.
  Widget view();

  /// Takes a photo, as a JPEG.
  Future<Uint8List> take();

  /// The photo last taken, turned clockwise.
  Future<Uint8List> turned(int quarters);

  void close();
}

class WebcamException implements Exception {
  const WebcamException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Takes a photo with [webcam], and closes it. Pops with a [NewPhoto].
class WebcamPage extends StatefulWidget {
  const WebcamPage({super.key, required this.webcam});

  final Webcam webcam;

  @override
  State<WebcamPage> createState() => _WebcamPageState();
}

class _WebcamPageState extends State<WebcamPage> {
  final _keys = FocusNode();
  bool _busy = false;
  bool _open = false;
  String? _error;
  Uint8List? _taken;
  int _quarters = 0;

  Webcam get _webcam => widget.webcam;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _webcam.close();
    _keys.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await job();
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _start([String? id]) => _run(() async {
    _open = false;
    await _webcam.open(id);
    _open = true;
  });

  Future<void> _take() => _run(() async {
    _taken = await _webcam.take();
    _quarters = 0;
  });

  Future<void> _use() => _run(() async {
    final photo = _quarters == 0 ? _taken! : await _webcam.turned(_quarters);
    if (!mounted) return;
    Navigator.pop(context, NewPhoto(photo, 'photo.jpg', type: 'image/jpeg'));
  });

  void _rotate() => setState(() => _quarters = (_quarters + 1) % 4);

  void _retake() => setState(() {
    _taken = null;
    _error = null;
  });

  /// What Enter does.
  VoidCallback? get _next => _busy
      ? null
      : _taken != null
      ? _use
      : _open
      ? _take
      : _start;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final reviewing = _taken != null && !_busy;
    final VoidCallback? run;
    switch (event.logicalKey) {
      // Otherwise it is for the button that has the focus.
      case LogicalKeyboardKey.enter when node.hasPrimaryFocus:
        run = _next;
      case LogicalKeyboardKey.escape:
        run = () => Navigator.pop(context);
      case LogicalKeyboardKey.keyR when reviewing:
        run = _rotate;
      case LogicalKeyboardKey.keyC when reviewing:
        run = _retake;
      default:
        return KeyEventResult.ignored;
    }
    // Holding Enter mustn't take a photo and use it unseen.
    if (event is KeyDownEvent) run?.call();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final taken = _taken;
    return Focus(
      focusNode: _keys,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Take photo'),
          actions: [
            if (taken == null && _webcam.all.length > 1)
              PopupMenuButton<String>(
                tooltip: 'Choose a camera',
                icon: const Icon(Icons.cameraswitch_outlined),
                enabled: !_busy,
                onSelected: _start,
                itemBuilder: (_) => [
                  for (final (i, c) in _webcam.all.indexed)
                    CheckedPopupMenuItem(
                      value: c.id,
                      checked: c.id == _webcam.chosen,
                      child: Text(c.name.isEmpty ? 'Camera ${i + 1}' : c.name),
                    ),
                ],
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: taken != null
                      ? RotatedBox(
                          quarterTurns: _quarters,
                          child: Image.memory(
                            taken,
                            semanticLabel: 'The photo taken',
                          ),
                        )
                      : _open
                      ? _webcam.view()
                      : _error == null
                      ? const CircularProgressIndicator()
                      : const Icon(Icons.no_photography_outlined, size: 64),
                ),
              ),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Text(error, textAlign: TextAlign.center),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (taken != null) ...[
                      _button('Retake', 'C', Icons.replay, _retake),
                      _button(
                        'Rotate',
                        'R',
                        Icons.rotate_90_degrees_cw_outlined,
                        _rotate,
                      ),
                    ],
                    Tooltip(
                      message: hasKeyboard ? 'Key: Enter' : '',
                      child: FilledButton.icon(
                        onPressed: _next,
                        icon: Icon(
                          taken != null
                              ? Icons.check
                              : _error != null && !_open
                              ? Icons.refresh
                              : Icons.photo_camera_outlined,
                        ),
                        label: Text(
                          taken != null
                              ? 'Use photo'
                              : _error != null && !_open
                              ? 'Retry'
                              : 'Take photo',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _button(String label, String key, IconData icon, VoidCallback run) =>
      Tooltip(
        message: hasKeyboard ? 'Key: $key' : '',
        child: OutlinedButton.icon(
          onPressed: _busy ? null : run,
          icon: Icon(icon),
          label: Text(label),
        ),
      );
}
