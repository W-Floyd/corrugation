import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import 'new_photo.dart';

/// Takes photos dragged in from outside the app, unless something covers the page.
class PhotoDrop extends StatelessWidget {
  const PhotoDrop({
    super.key,
    this.enabled = true,
    this.onOver,
    required this.onDrop,
    required this.child,
  });

  final bool enabled;

  /// Where on the screen they are being dragged; null once they no longer are.
  final void Function(Offset? at)? onOver;
  final void Function(List<NewPhoto> photos, Offset at) onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) => DropTarget(
    // It would hear of drops on whatever covers it too.
    enable: enabled && (ModalRoute.isCurrentOf(context) ?? true),
    onDragEntered: (d) => onOver?.call(d.globalPosition),
    onDragUpdated: (d) => onOver?.call(d.globalPosition),
    onDragExited: (_) => onOver?.call(null),
    onDragDone: (d) => _read(context, d),
    child: child,
  );

  Future<void> _read(BuildContext context, DropDoneDetails dropped) async {
    final say = ScaffoldMessenger.of(context);
    final files = [
      for (final f in dropped.files)
        if (f is! DropItemDirectory && isPhoto(f.name, f.mimeType)) f,
    ];
    if (files.isEmpty) {
      if (dropped.files.isNotEmpty) {
        say.showSnackBar(
          const SnackBar(content: Text('Only photos can be dropped here')),
        );
      }
      return;
    }
    try {
      final photos = await readPhotos(files);
      if (context.mounted) onDrop(photos, dropped.globalPosition);
    } catch (e) {
      say.showSnackBar(
        SnackBar(content: Text('Couldn’t read what was dropped: $e')),
      );
    }
  }
}

/// Says over the bottom of [child] what dropping would do.
class DropHint extends StatelessWidget {
  const DropHint({super.key, required this.text, required this.child});

  /// Null while nothing is being dragged.
  final String? text;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (text case final text?)
          IgnorePointer(
            child: Align(
              alignment: const Alignment(0, 0.9),
              child: Material(
                color: colors.tertiaryContainer,
                elevation: 6,
                borderRadius: BorderRadius.circular(24),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Text(
                    text,
                    style: TextStyle(color: colors.onTertiaryContainer),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
