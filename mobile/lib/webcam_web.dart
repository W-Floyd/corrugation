import 'dart:async';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'webcam.dart';

const _viewType = 'corrugation/webcam';

// Shared with the existing site.
const _lastUsed = 'camera_device_id';

/// The one whose [Webcam.view] shows. Views can only be registered once, by name.
BrowserWebcam? _current;

/// The browser's cameras.
class BrowserWebcam implements Webcam {
  BrowserWebcam() {
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int _) => _current!._show(),
    );
  }

  web.HTMLVideoElement? _video;
  final _still = web.document.createElement('canvas') as web.HTMLCanvasElement;
  web.MediaStream? _stream;
  bool _closed = false;

  @override
  List<({String id, String name})> all = const [];

  @override
  String? chosen;

  @override
  Future<void> open([String? id]) async {
    _stop();
    final storage = web.window.localStorage;
    final wanted = id ?? storage.getItem(_lastUsed) ?? '';
    final media = web.window.navigator.mediaDevices;
    final web.MediaStream stream;
    try {
      stream = await media
          .getUserMedia(
            web.MediaStreamConstraints(
              audio: false.toJS,
              video: web.MediaTrackConstraints(
                // Not exact, as the last one used may be gone.
                deviceId: wanted.isEmpty
                    ? ''.toJS
                    : web.ConstrainDOMStringParameters(ideal: wanted.toJS),
                width: web.ConstrainULongRange(ideal: 3840),
                height: web.ConstrainULongRange(ideal: 2160),
              ),
            ),
          )
          .toDart;
    } catch (e) {
      throw WebcamException(explainCameraError(e));
    }
    if (_closed) return endStream(stream);
    _stream = stream;
    chosen = stream.getVideoTracks().toDart.first.getSettings().deviceId;
    // Browsers name them only once one may be used.
    all = [
      for (final d in (await media.enumerateDevices().toDart).toDart)
        if (d.kind == 'videoinput') (id: d.deviceId, name: d.label),
    ];
    if (chosen case final id?) storage.setItem(_lastUsed, id);
  }

  @override
  Widget view() {
    _current = this;
    // The next stream may open before this has been off the page for a frame.
    return HtmlElementView(key: ObjectKey(_stream), viewType: _viewType);
  }

  /// Anew each time, as browsers pause a video that is taken off the page.
  web.HTMLVideoElement _show() =>
      _video = web.document.createElement('video') as web.HTMLVideoElement
        ..muted = true
        ..autoplay = true
        ..playsInline = true
        ..srcObject = _stream
        ..style.width = '100%'
        ..style.height = '100%'
        ..style.objectFit = 'contain'
        ..style.pointerEvents = 'none';

  @override
  Future<Uint8List> take() {
    final video = _video;
    if (video == null || video.videoWidth == 0) {
      throw const WebcamException('The camera shows nothing yet');
    }
    _still
      ..width = video.videoWidth
      ..height = video.videoHeight;
    _still.context2D.drawImage(video, 0, 0);
    return canvasBytes(_still, 'image/jpeg');
  }

  @override
  Future<Uint8List> turned(int quarters) {
    final (w, h) = (_still.width, _still.height);
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = quarters.isOdd ? h : w
      ..height = quarters.isOdd ? w : h;
    canvas.context2D
      ..translate(canvas.width / 2, canvas.height / 2)
      ..rotate(quarters * pi / 2)
      ..drawImage(_still, -w / 2, -h / 2);
    return canvasBytes(canvas, 'image/jpeg');
  }

  void _stop() {
    if (_stream case final stream?) endStream(stream);
    _stream = null;
    _video?.srcObject = null;
    _video = null;
  }

  @override
  void close() {
    if (_current == this) _current = null;
    _closed = true;
    _stop();
  }
}

/// What to say when a camera can't be opened.
String explainCameraError(Object e) {
  final error = e as JSAny;
  if (!error.isA<web.DOMException>()) return 'Couldn’t open the camera: $e';
  final problem = error as web.DOMException;
  return switch (problem.name) {
    'NotAllowedError' =>
      'The browser may not use the camera. Allow it for this site, then retry.',
    'NotFoundError' => 'No camera found',
    'NotReadableError' => 'Couldn’t open the camera. Is another app using it?',
    _ => 'Couldn’t open the camera: ${problem.message}',
  };
}

void endStream(web.MediaStream stream) {
  for (final track in stream.getTracks().toDart) {
    track.stop();
  }
}

Future<Uint8List> canvasBytes(web.HTMLCanvasElement canvas, String type) async {
  final done = Completer<web.Blob?>();
  canvas.toBlob(
    ((web.Blob? blob) => done.complete(blob)).toJS,
    type,
    0.92.toJS,
  );
  final blob = await done.future;
  if (blob == null) {
    throw const WebcamException('The browser couldn’t make the photo');
  }
  return (await blob.arrayBuffer().toDart).toDart.asUint8List();
}
