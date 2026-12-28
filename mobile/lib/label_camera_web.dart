import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'code_tracker.dart';
import 'label_camera.dart';
import 'label_tracker.dart';
import 'webcam_web.dart';

/// What LabelCamera.kt is on Android, but for look-alikes.
class BrowserLabelCamera extends StatefulWidget {
  const BrowserLabelCamera({
    super.key,
    required this.onCreated,
    required this.onEvent,
  });

  final void Function(CameraCall) onCreated;
  final void Function(String event, Object? arguments) onEvent;

  @override
  State<BrowserLabelCamera> createState() => _BrowserLabelCameraState();
}

class _BrowserLabelCameraState extends State<BrowserLabelCamera> {
  static const _scanRest = Duration(milliseconds: 150);

  web.HTMLVideoElement? _video;
  web.MediaStreamTrack? _track;
  late final JSFunction _onVisibility = _visibilityChanged.toJS;

  /// Counts openings and closings, so that late answers to old ones are dropped.
  int _opening = 0;

  final _tracker = CodeTracker();

  /// Follows known codes in every frame it can; the other makes the slower search for new ones.
  final _follower = _Reader();
  final _scanner = _Reader();
  bool _following = false;
  bool _scanning = false;
  bool _failed = false;

  /// How many pictures in a row have failed.
  int _unpictured = 0;
  static const _mostUnpictured = 60;

  final _sinceScan = Stopwatch()..start();
  Size _size = Size.zero;

  Timer? _refocus;

  final _sinceStats = Stopwatch()..start();
  int _frames = 0;
  int _scanMs = 0;
  int _codes = 0;

  @override
  void initState() {
    super.initState();
    web.document.addEventListener('visibilitychange', _onVisibility);
  }

  @override
  void dispose() {
    web.document.removeEventListener('visibilitychange', _onVisibility);
    _close();
    _follower.close();
    _scanner.close();
    super.dispose();
  }

  void _start(web.HTMLVideoElement video) {
    _video = video
      ..muted = true
      ..autoplay = true
      ..playsInline = true
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.objectFit = 'cover'
      ..style.pointerEvents = 'none';
    widget.onCreated(_call);
    _open();
  }

  /// Phones end or freeze the picture of a page that isn't showing, so start over.
  void _visibilityChanged(web.Event _) =>
      web.document.hidden ? _close() : _open();

  Future<void> _open() async {
    _close();
    final opening = _opening;
    final web.MediaStream stream;
    try {
      stream = await web.window.navigator.mediaDevices
          .getUserMedia(
            {
                  'audio': false,
                  'video': {
                    'facingMode': {'ideal': 'environment'},
                    // As many pixels as there are: small labels need them.
                    'width': {'ideal': 4032},
                    'height': {'ideal': 3024},
                    // Otherwise Chrome crops a tall picture to that shape.
                    'resizeMode': {'ideal': 'none'},
                  },
                }.jsify()!
                as web.MediaStreamConstraints,
          )
          .toDart;
    } catch (e) {
      if (mounted && opening == _opening) _fail(explainCameraError(e));
      return;
    }
    if (!mounted || opening != _opening) return endStream(stream);
    final track = _track = stream.getVideoTracks().toDart.first;
    final video = _video!..srcObject = stream;
    _watch(video, opening);
    final can = _capabilities(track);
    final zoom = can?['zoom'] as JSObject?;
    widget.onEvent('ready', {
      'torch': can?['torch'].dartify() == true,
      'minZoom': _number(zoom?['min']) ?? 1.0,
      'maxZoom': _number(zoom?['max']) ?? 1.0,
      'focus': _canFocus(can),
    });
  }

  void _close() {
    _opening++;
    _refocus?.cancel();
    _track?.stop();
    _track = null;
    _video?.srcObject = null;
    _tracker.clear();
  }

  void _fail(String problem) {
    if (_failed) return;
    _failed = true;
    _close();
    widget.onEvent('error', problem);
  }

  void _watch(web.HTMLVideoElement video, int opening) {
    video.requestVideoFrameCallback(
      ((JSAny? _, JSAny? _) {
        if (!mounted || opening != _opening) return;
        _watch(video, opening);
        if (!_following) _onFrame(video, opening);
      }).toJS,
    );
  }

  Future<void> _onFrame(web.HTMLVideoElement video, int opening) async {
    final size = Size(
      video.videoWidth.toDouble(),
      video.videoHeight.toDouble(),
    );
    if (size.shortestSide < 16) return;
    _following = true;
    try {
      // The phone was turned.
      if (size != _size) _tracker.clear();
      _size = size;
      final windows = _tracker.windows(size);
      final scan = !_scanning && _sinceScan.elapsed > _scanRest;
      if (windows.isEmpty && !scan) return;
      // Both of this same frame.
      final (one, other) = await (
        windows.isEmpty ? Future.value() : _picture(video),
        scan ? _picture(video) : Future.value(),
      ).wait;
      if (one == null && other == null) return;
      List<ScannedCode> codes = const [];
      if (one != null) {
        try {
          codes = _tracker.follow(await _follower.read(one, windows));
        } catch (_) {
          other?.close();
          rethrow;
        }
      }
      if (!mounted || opening != _opening) return other?.close();
      if (one != null) {
        widget.onEvent('codes', (
          size: size,
          codes: codes,
          spots: const <LookAlike>[],
        ));
      }
      if (other != null) unawaited(_scan(other, opening));
      _count(size, codes.length);
    } catch (e) {
      if (mounted && opening == _opening) _fail('Couldn’t read codes: $e');
    } finally {
      _following = false;
    }
  }

  /// Null for the odd one that fails, as when memory is short.
  Future<web.ImageBitmap?> _picture(web.HTMLVideoElement video) async {
    try {
      final picture = await web.window.createImageBitmap(video).toDart;
      _unpictured = 0;
      return picture;
    } catch (_) {
      if (++_unpictured > _mostUnpictured) rethrow;
      return null;
    }
  }

  Future<void> _scan(web.ImageBitmap picture, int opening) async {
    _scanning = true;
    final at = _tracker.drift;
    final time = Stopwatch()..start();
    try {
      final found = await _scanner.read(picture, null);
      if (mounted && opening == _opening) _tracker.add(found, at);
    } catch (e) {
      if (mounted && opening == _opening) _fail('Couldn’t read codes: $e');
    } finally {
      _scanMs = time.elapsedMilliseconds;
      _sinceScan.reset();
      _scanning = false;
    }
  }

  void _count(Size size, int codes) {
    _frames++;
    _codes = max(_codes, codes);
    final ms = _sinceStats.elapsedMilliseconds;
    if (ms < 1000) return;
    widget.onEvent(
      'stats',
      '${size.width.round()}×${size.height.round()} · '
          '${(_frames * 1000 / ms).round()} fps · scan $_scanMs ms · '
          '$_codes codes',
    );
    _sinceStats.reset();
    _frames = 0;
    _codes = 0;
  }

  Future<Object?> _call(String method, [Object? arguments]) async {
    switch (method) {
      case 'zoom':
        await _set({'zoom': arguments});
      case 'torch':
        await _set({'torch': arguments});
      case 'focus':
        final [x, y] = arguments! as List<double>;
        await _focus(Offset(x, y));
      case 'snap':
        final [left, top, width, height] = arguments! as List<double>;
        return _snap(Rect.fromLTWH(left, top, width, height));
      case 'snapAll':
        return _snapAll();
    }
    return null;
  }

  /// Not in package:web, nor in every browser.
  static JSObject? _capabilities(web.MediaStreamTrack track) =>
      track.has('getCapabilities')
      ? track.callMethod<JSObject>('getCapabilities'.toJS)
      : null;

  static double? _number(JSAny? value) => (value.dartify() as num?)?.toDouble();

  static bool _canFocus(JSObject? can) => switch (can?['focusMode'].dartify()) {
    final List<Object?> modes => modes.contains('single-shot'),
    _ => false,
  };

  Future<void> _set(Map<String, Object?> wanted) async {
    try {
      await _track
          ?.applyConstraints(
            {
                  'advanced': [wanted],
                }.jsify()
                as web.MediaTrackConstraints,
          )
          .toDart;
    } catch (_) {
      // Only offered, and often superseded by the next one.
    }
  }

  /// The view shows the middle of the picture.
  Offset _inPicture(Offset fraction) {
    final video = _video!;
    final view = Size(
      video.clientWidth.toDouble(),
      video.clientHeight.toDouble(),
    );
    final picture = Size(
      video.videoWidth.toDouble(),
      video.videoHeight.toDouble(),
    );
    final origin = projectToView(Offset.zero, picture, view);
    final scale =
        (projectToView(Offset(picture.width, 0), picture, view) - origin).dx /
        picture.width;
    return (Offset(fraction.dx * view.width, fraction.dy * view.height) -
            origin) /
        scale;
  }

  Future<void> _focus(Offset at) async {
    final video = _video;
    if (video == null || video.videoWidth == 0) return;
    final point = _inPicture(at);
    _refocus?.cancel();
    _refocus = Timer(
      const Duration(seconds: 10),
      () => _set({'focusMode': 'continuous'}),
    );
    await _set({
      'focusMode': 'single-shot',
      'pointsOfInterest': [
        {
          'x': (point.dx / video.videoWidth).clamp(0, 1),
          'y': (point.dy / video.videoHeight).clamp(0, 1),
        },
      ],
    });
  }

  /// Null before there is a picture.
  Future<Uint8List?> _snap(Rect part) async {
    final video = _video;
    if (video == null || video.videoWidth == 0) return null;
    return _cut(
      video,
      Rect.fromPoints(_inPicture(part.topLeft), _inPicture(part.bottomRight)),
    );
  }

  /// Null before there is a picture.
  Future<List<Uint8List>?> _snapAll() async {
    final video = _video;
    if (video == null || video.videoWidth == 0) return null;
    final picture = Size(
      video.videoWidth.toDouble(),
      video.videoHeight.toDouble(),
    );
    return squaresOf(picture).map((square) => _cut(video, square)).wait;
  }

  Future<Uint8List> _cut(web.HTMLVideoElement video, Rect from) {
    final scale = min(1.0, 1000 / from.longestSide);
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = max(1, (from.width * scale).round())
      ..height = max(1, (from.height * scale).round());
    canvas.context2D.drawImage(
      video,
      from.left,
      from.top,
      from.width,
      from.height,
      0,
      0,
      canvas.width,
      canvas.height,
    );
    return canvasBytes(canvas, 'image/png');
  }

  @override
  // The view would otherwise win every tap from the page around it.
  Widget build(BuildContext context) => IgnorePointer(
    child: HtmlElementView.fromTagName(
      tagName: 'video',
      onElementCreated: (video) => _start(video as web.HTMLVideoElement),
    ),
  );
}

/// A label_reader.js, which reads one picture at a time.
class _Reader {
  _Reader() {
    _worker
      ..onmessage = ((web.MessageEvent e) {
        final answer = e.data.dartify()! as Map<Object?, Object?>;
        final waiting = _waiting;
        _waiting = null;
        if (answer['error'] case final String problem) {
          waiting?.completeError(problem);
        } else {
          waiting?.complete(parseCodes(answer['codes']! as List));
        }
      }).toJS
      ..onerror = ((web.Event _) {
        _broken = true;
        _waiting?.completeError(_unloaded);
        _waiting = null;
      }).toJS;
  }

  static const _unloaded = 'the reader didn’t load';

  // Relative to the page's base address.
  final _worker = web.Worker('label_reader.js'.toJS);
  Completer<List<ScannedCode>>? _waiting;
  bool _broken = false;

  /// In [parts] of the [picture], or everywhere. Uses up the picture.
  Future<List<ScannedCode>> read(web.ImageBitmap picture, List<Rect>? parts) {
    if (_broken) return Future.error(_unloaded);
    final waiting = _waiting = Completer();
    final question = JSObject()
      ..['bitmap'] = picture
      ..['parts'] = parts == null
          ? null
          : [
              for (final p in parts) [p.left, p.top, p.width, p.height],
            ].jsify();
    _worker.postMessage(question, [picture].toJS);
    return waiting.future;
  }

  void close() => _worker.terminate();
}
