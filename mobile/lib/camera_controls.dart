import 'package:flutter/material.dart';

import 'label_camera.dart';

/// Shows for a moment where the camera was told to focus. A new key shows it anew.
class FocusRing extends StatelessWidget {
  const FocusRing({super.key, required this.at});

  final Offset at;

  static const _size = 72.0;

  @override
  Widget build(BuildContext context) => Positioned(
    left: at.dx - _size / 2,
    top: at.dy - _size / 2,
    child: IgnorePointer(
      child: TweenAnimationBuilder(
        tween: Tween(begin: 1.0, end: 0.0),
        duration: const Duration(milliseconds: 1200),
        curve: Curves.easeInQuint,
        builder: (context, left, child) => Opacity(opacity: left, child: child),
        child: Container(
          width: _size,
          height: _size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
          ),
        ),
      ),
    ),
  );
}

/// Nothing, unless zoomed.
class ZoomReset extends StatelessWidget {
  const ZoomReset(this.camera, {super.key});

  final LabelCameraController camera;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: camera.zoom,
    builder: (context, zoom, _) => (zoom - 1).abs() < 0.05
        ? const SizedBox.shrink()
        : ActionChip(
            avatar: const Icon(Icons.close),
            label: Text('${zoom.toStringAsFixed(1)}×'),
            tooltip: 'Reset zoom',
            onPressed: () => camera.setZoom(1),
          ),
  );
}

/// Nothing, without a torch.
class TorchButton extends StatelessWidget {
  const TorchButton(this.camera, {super.key});

  final LabelCameraController camera;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: camera.torch,
    builder: (context, on, _) => on == null
        ? const SizedBox.shrink()
        : IconButton(
            tooltip: 'Torch',
            icon: Icon(on ? Icons.flash_on : Icons.flash_off),
            onPressed: camera.toggleTorch,
          ),
  );
}
