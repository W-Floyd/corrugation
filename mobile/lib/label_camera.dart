import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'platform.dart';

/// A QR code with its corners, clockwise from its own top left, in frame coordinates.
typedef ScannedCode = ({String text, List<Offset> corners});

/// A place that looks like what is sought, in frame coordinates.
typedef LookAlike = ({Offset at, double score});

/// Everything found in one upright camera frame of [size]. The best of [spots] is first.
typedef ScannedFrame = ({
  Size size,
  List<ScannedCode> codes,
  List<LookAlike> spots,
});

ScannedFrame parseFrame(Map<Object?, Object?> m) => (
  size: Size(m['width']! as double, m['height']! as double),
  codes: parseCodes(m['codes']! as List),
  spots: [
    for (final s in (m['spots'] as List? ?? const []).cast<List<Object?>>())
      (at: Offset(s[0]! as double, s[1]! as double), score: s[2]! as double),
  ],
);

List<ScannedCode> parseCodes(List<Object?> codes) => [
  for (final c in codes.cast<Map<Object?, Object?>>())
    (text: c['text']! as String, corners: _offsets(c['corners']! as List)),
];

List<Offset> _offsets(List<Object?> flat) => [
  for (var i = 0; i + 1 < flat.length; i += 2)
    // Browsers have only one kind of number.
    Offset((flat[i]! as num).toDouble(), (flat[i + 1]! as num).toDouble()),
];

/// Overlapping squares that cover [picture], as image models look only at the middle square.
List<Rect> squaresOf(Size picture) {
  final side = picture.shortestSide;
  final count = (picture.longestSide / side).ceil();
  final step = count < 2 ? 0.0 : (picture.longestSide - side) / (count - 1);
  return [
    for (var i = 0; i < count; i++)
      (picture.width > picture.height
              ? Offset(i * step, 0)
              : Offset(0, i * step)) &
          Size.square(side),
  ];
}

/// Tells the camera behind a view to do something.
typedef CameraCall =
    Future<Object?> Function(String method, [Object? arguments]);

class LabelCameraController {
  CameraCall? _call;
  var _zoomRange = (min: 1.0, max: 1.0);

  /// Magnification; below 1 is the ultrawide lens, on phones with one.
  final zoom = ValueNotifier<double>(1);

  /// Null while the phone has no torch, or the camera isn't up yet.
  final torch = ValueNotifier<bool?>(null);

  /// How well it is doing. Only from cameras on trial.
  final stats = ValueNotifier<String?>(null);

  /// Whether [focus] does anything.
  bool canFocus = true;

  void setZoom(double ratio) {
    zoom.value = ratio.clamp(_zoomRange.min, _zoomRange.max);
    _call?.call('zoom', zoom.value);
  }

  /// Focuses for a while on a point of the view, in fractions of its size.
  void focus(Offset at) => _call?.call('focus', [at.dx, at.dy]);

  /// A PNG of [part] of the view, in fractions of its size.
  Future<Uint8List> snap(Rect part) async {
    final png = await _call?.call('snap', [
      part.left,
      part.top,
      part.width,
      part.height,
    ]);
    return png as Uint8List? ?? (throw StateError('The camera isn’t ready'));
  }

  /// PNGs of [squaresOf] the camera's whole picture, which is more than the view shows.
  Future<List<Uint8List>> snapAll() async {
    final pngs = await _call
        ?.call('snapAll')
        // The next picture may never come.
        .timeout(const Duration(seconds: 5));
    return (pngs as List?)?.cast<Uint8List>() ??
        (throw StateError('The camera isn’t ready'));
  }

  /// Takes a photo of all the camera sees, as a JPEG. Only with [LabelCamera.photos].
  Future<Uint8List> take() async {
    final jpeg = await _call
        ?.call('take')
        // Generous, as the dark takes longer.
        .timeout(const Duration(seconds: 15));
    return jpeg as Uint8List? ?? (throw StateError('The camera isn’t ready'));
  }

  List<Uint8List> _sought = const [];

  /// Points out what looks like the thing in [photos]; none to stop.
  void seek(List<Uint8List> photos) {
    if (photos.isEmpty && _sought.isEmpty) return;
    _sought = photos;
    _call?.call('seek', photos);
  }

  void toggleTorch() {
    final on = torch.value;
    if (on == null) return;
    torch.value = !on;
    _call?.call('torch', !on);
  }

  void dispose() {
    zoom.dispose();
    torch.dispose();
    stats.dispose();
  }
}

/// Live camera preview, filling its box, that reports the QR codes in each frame.
///
/// Needs the camera permission first. Pauses with the app.
class LabelCamera extends StatelessWidget {
  const LabelCamera({
    super.key,
    required this.controller,
    required this.onFrame,
    required this.onError,
    this.onLookError,
    this.photos = false,
  });

  final LabelCameraController controller;
  final void Function(ScannedFrame) onFrame;
  final void Function(String) onError;

  /// Look-alikes can't be found; codes still can.
  final void Function(String)? onLookError;

  /// Whether to take photos too, at the cost of reading labels from less far away.
  final bool photos;

  @override
  Widget build(BuildContext context) => labelCameraView(
    photos: photos,
    onCreated: (call) {
      controller._call = call;
      if (controller._sought.isNotEmpty) controller.seek(controller._sought);
    },
    onEvent: (event, arguments) {
      if (!context.mounted) return;
      switch (event) {
        case 'frame':
          onFrame(parseFrame(arguments! as Map));
        case 'codes':
          onFrame(arguments! as ScannedFrame);
        case 'ready':
          final info = arguments! as Map;
          controller.torch.value = info['torch'] == true ? false : null;
          controller.canFocus = info['focus'] != false;
          controller._zoomRange = (
            min: info['minZoom'] as double,
            max: info['maxZoom'] as double,
          );
        case 'stats':
          controller.stats.value = arguments! as String;
        case 'error':
          onError(arguments! as String);
        case 'lookError':
          onLookError?.call(arguments! as String);
      }
    },
  );
}
