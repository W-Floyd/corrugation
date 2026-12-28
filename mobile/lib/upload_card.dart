import 'package:flutter/material.dart';

import 'pulse.dart';
import 'record_card.dart';
import 'uploads.dart';

/// Stands in for a new item until the server has it.
class UploadCard extends StatelessWidget {
  const UploadCard({super.key, required this.upload, required this.onTap});

  final Upload upload;

  /// Adds a photo, or, if it failed, says what can be done.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final failed = upload.error != null;
    final photos = upload.photos;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: failed ? colors.error : colors.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: colors.surfaceContainerHighest,
                    child: photos.isEmpty
                        ? Icon(
                            Icons.label_outline,
                            size: 40,
                            color: colors.outline,
                          )
                        : Opacity(
                            opacity: 0.6,
                            child: Image.memory(
                              photos.first.bytes,
                              fit: BoxFit.cover,
                              cacheWidth: 600,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) =>
                                  const Icon(Icons.image_outlined),
                            ),
                          ),
                  ),
                  if (photos.length > 1)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: CardBadge(
                        Icons.photo_library_outlined,
                        '${photos.length}',
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              height: MediaQuery.textScalerOf(
                context,
              ).scale(RecordCard.textHeight),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (upload.name.isNotEmpty)
                      Text(
                        upload.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                    failed
                        ? Text(
                            'Couldn’t upload',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: colors.error),
                          )
                        : const Pulse(
                            child: Text(
                              'Uploading…',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                    Flexible(
                      child: Text(
                        failed ? 'Tap for what to do' : 'Tap to add a photo',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
