import 'package:flutter/material.dart';

import 'api.dart';

/// A record's photo, as the server's small preview.
class Photo extends StatelessWidget {
  const Photo(this.api, this.id, {super.key, this.fit = BoxFit.cover});

  final Api api;
  final int id;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => Image.network(
    '${api.artifact(id)}',
    headers: api.headers,
    fit: fit,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) =>
        const Center(child: Icon(Icons.broken_image_outlined)),
  );
}

/// Full-screen photos, swiped between and pinched to zoom.
class PhotoPage extends StatelessWidget {
  const PhotoPage({
    super.key,
    required this.api,
    required this.photos,
    this.first = 0,
  });

  final Api api;
  final List<int> photos;
  final int first;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    extendBodyBehindAppBar: true,
    appBar: AppBar(
      backgroundColor: Colors.transparent,
      foregroundColor: Colors.white,
    ),
    body: PageView(
      controller: PageController(initialPage: first),
      children: [
        for (final id in photos)
          InteractiveViewer(
            maxScale: 8,
            child: Center(
              child: Image.network(
                '${api.artifact(id, original: true)}',
                headers: api.headers,
                // Shows the preview until the original arrives, or if it is in a format that can't
                // be shown.
                frameBuilder: (_, child, frame, _) =>
                    frame == null ? _preview(id) : child,
                errorBuilder: (_, _, _) => _preview(id),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _preview(int id) =>
      SizedBox.expand(child: Photo(api, id, fit: BoxFit.contain));
}
