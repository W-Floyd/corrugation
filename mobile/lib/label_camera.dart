import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A QR code with its corners, clockwise from its own top left, in frame coordinates.
typedef ScannedCode = ({String text, List<Offset> corners});

/// Every code found in one upright camera frame of [size].
typedef ScannedFrame = ({Size size, List<ScannedCode> codes});

ScannedFrame parseFrame(Map<Object?, Object?> m) => (
  size: Size(m['width']! as double, m['height']! as double),
  codes: [
    for (final c in (m['codes']! as List).cast<Map<Object?, Object?>>())
      (text: c['text']! as String, corners: _offsets(c['corners']! as List)),
  ],
);

List<Offset> _offsets(List<Object?> flat) => [
  for (var i = 0; i + 1 < flat.length; i += 2)
    Offset(flat[i]! as double, flat[i + 1]! as double),
];

class LabelCameraController {
  MethodChannel? _channel;
  var _zoomRange = (min: 1.0, max: 1.0);

  /// Magnification; below 1 is the ultrawide lens, on phones with one.
  final zoom = ValueNotifier<double>(1);

  /// Null while the phone has no torch, or the camera isn't up yet.
  final torch = ValueNotifier<bool?>(null);

  void setZoom(double ratio) {
    zoom.value = ratio.clamp(_zoomRange.min, _zoomRange.max);
    _channel?.invokeMethod<void>('zoom', zoom.value);
  }

  void toggleTorch() {
    final on = torch.value;
    if (on == null) return;
    torch.value = !on;
    _channel?.invokeMethod<void>('torch', !on);
  }

  void dispose() {
    zoom.dispose();
    torch.dispose();
  }
}

/// Live camera preview, filling its box, that reports the QR codes in each frame. Android only.
///
/// Needs the camera permission first. Pauses with the app.
class LabelCamera extends StatelessWidget {
  const LabelCamera({
    super.key,
    required this.controller,
    required this.onFrame,
    required this.onError,
  });

  final LabelCameraController controller;
  final void Function(ScannedFrame) onFrame;
  final void Function(String) onError;

  @override
  Widget build(BuildContext context) => AndroidView(
    viewType: 'corrugation/label_camera',
    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    onPlatformViewCreated: (id) {
      controller._channel = MethodChannel('corrugation/label_camera/$id')
        ..setMethodCallHandler((call) async {
          if (!context.mounted) return;
          switch (call.method) {
            case 'frame':
              onFrame(parseFrame(call.arguments as Map));
            case 'ready':
              final info = call.arguments as Map;
              controller.torch.value = info['torch'] == true ? false : null;
              controller._zoomRange = (
                min: info['minZoom'] as double,
                max: info['maxZoom'] as double,
              );
            case 'error':
              onError(call.arguments as String);
          }
        });
    },
  );
}
