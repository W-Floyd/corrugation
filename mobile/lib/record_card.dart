import 'package:flutter/material.dart';

import 'api.dart';
import 'inventory.dart';
import 'photo.dart';
import 'pulse.dart';

/// "#CZM2 · ×3", or empty.
String recordFacts(Record r) => [
  if ((r.ref ?? '').trim().isNotEmpty && r.ref!.trim() != r.name)
    '#${r.ref!.trim()}',
  if (r.quantity != null) '×${r.quantity}',
].join(' · ');

String pathOf(List<Record> containers) =>
    containers.isEmpty ? 'World' : containers.map((r) => r.name).join(' › ');

/// Tells a record without a photo apart, by the same colour everywhere. The golden angle keeps those of
/// records made in a row far apart.
({Color back, Color front}) tileColors(int id, Brightness brightness) {
  final hue = id * 137.508 % 360;
  Color at(double lightness) =>
      HSLColor.fromAHSL(1, hue, 0.45, lightness).toColor();
  return brightness == Brightness.light
      ? (back: at(0.82), front: at(0.3))
      : (back: at(0.24), front: at(0.75));
}

class RecordCard extends StatelessWidget {
  const RecordCard({
    super.key,
    required this.record,
    required this.api,
    required this.inside,
    this.path,
    this.suggested,
    this.suggesting = false,
    this.failed = false,
    this.selected = false,
    this.target = false,
    this.uploading = false,
    required this.onTap,
    required this.onDetails,
  });

  /// Room for the text under the photo, before the system's text scaling.
  static const textHeight = 100.0;

  final Record record;
  final Api api;

  /// How many records are directly inside.
  final int inside;

  /// Where it is, for search results.
  final String? path;
  final bool selected;

  /// Something is being held over it, to drop.
  final bool target;

  /// More photos of it are on their way.
  final bool uploading;

  /// The AI's name for it, standing in for a missing one.
  final String? suggested;

  /// The AI is still working on [suggested], or on what is to replace it.
  final bool suggesting;

  /// The AI couldn't make one.
  final bool failed;
  final VoidCallback onTap;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final facts = recordFacts(record);
    final tile = tileColors(record.id, theme.brightness);
    // Until there is one, a reference number tells more.
    final waiting =
        suggesting && suggested == null && (record.ref ?? '').trim().isEmpty;
    final standIn = suggested ?? (waiting ? 'Generating…' : null);
    final name = Text(
      standIn ?? record.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      semanticsLabel: waiting
          ? '${record.name}, AI suggestion generating'
          : null,
      style: standIn == null
          ? theme.textTheme.titleSmall
          : theme.textTheme.titleSmall?.copyWith(
              fontStyle: FontStyle.italic,
              color: colors.onSurfaceVariant,
            ),
    );
    final last = path ?? record.description?.trim() ?? '';
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: target ? colors.tertiaryContainer : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: target
            ? BorderSide(color: colors.tertiary, width: 3)
            : selected
            ? BorderSide(color: colors.primary, width: 3)
            : BorderSide(color: colors.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        onLongPress: onDetails,
        onSecondaryTap: onDetails,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: record.photos.isEmpty
                        ? tile.back
                        : colors.surfaceContainerHighest,
                    child: record.photos.isEmpty
                        ? Icon(
                            inside > 0
                                ? Icons.inventory_2_outlined
                                : Icons.label_outline,
                            size: 40,
                            color: tile.front,
                          )
                        : Photo(api, record.photos.first),
                  ),
                  if (uploading)
                    const Positioned(
                      left: 6,
                      top: 6,
                      child: Pulse(
                        child: CardBadge(
                          Icons.cloud_upload_outlined,
                          'Uploading…',
                        ),
                      ),
                    ),
                  if (inside > 0)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: CardBadge(Icons.inventory_2_outlined, '$inside'),
                    ),
                  if (record.photos.length > 1)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: CardBadge(
                        Icons.photo_library_outlined,
                        '${record.photos.length}',
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(textHeight),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    suggesting ? Pulse(child: name) : name,
                    if (suggesting && !waiting)
                      Text(
                        'Generating…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    if (failed)
                      Text(
                        'AI failed',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted?.copyWith(color: colors.error),
                      ),
                    if (facts.isNotEmpty)
                      Text(
                        facts,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    if (last.isNotEmpty)
                      Flexible(
                        child: Text(
                          last,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: muted,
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

class CardBadge extends StatelessWidget {
  const CardBadge(this.icon, this.text, {super.key});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black54,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.white),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 12)),
        ],
      ),
    ),
  );
}
