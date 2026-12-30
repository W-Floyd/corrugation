import 'package:flutter/material.dart';

import 'api.dart';
import 'commands.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'place.dart';
import 'pulse.dart';
import 'record_card.dart';
import 'trials.dart';

/// What can be done to a record.
enum RecordAction {
  find,
  edit,
  move,

  /// Into the container showing.
  moveHere,
  addPhoto,
  addInside,
  photoInside,
  similar,
  delete,
}

/// Shows everything about [record]; completes with the link to follow, if one was chosen.
Future<Query?> showRecordDetails(
  BuildContext context, {
  required Record record,
  required Inventory inventory,
  required Api api,
  Suggestion? Function()? suggestion,
  bool Function()? suggesting,
  String? Function()? suggestFailure,
  VoidCallback? onRetrySuggestion,
  required void Function(RecordAction) onAction,
  String Function(Record)? nameOf,
  String? here,
  Listenable? refresh,
}) {
  Widget details(BuildContext context, {bool photos = true, double inset = 0}) {
    RecordDetails view(BuildContext context) => RecordDetails(
      record: record,
      inventory: inventory,
      api: api,
      suggestion: suggestion?.call(),
      suggesting: suggesting?.call() ?? false,
      suggestFailure: suggestFailure?.call(),
      onRetrySuggestion: onRetrySuggestion,
      nameOf: nameOf,
      here: here,
      onAction: (action) {
        Navigator.pop(context);
        onAction(action);
      },
      onOpen: (link) => Navigator.pop(context, link),
      strip: photos,
      inset: inset,
    );
    // Suggestions arrive after the sheet opens; rebuild to show them.
    return refresh == null
        ? view(context)
        : ListenableBuilder(
            listenable: refresh,
            builder: (context, _) => view(context),
          );
  }

  return MediaQuery.sizeOf(context).width < _wide
      ? showModalBottomSheet<Query>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          useSafeArea: true,
          builder: details,
        )
      : showDialog<Query>(
          context: context,
          builder: (_) => Dialog(
            clipBehavior: Clip.antiAlias,
            child: _DialogDetails(record: record, api: api, details: details),
          ),
        );
}

/// Where a sheet at the bottom edge stops making sense.
const _wide = 720.0;

void openPhotos(BuildContext context, Api api, List<int> photos, int first) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PhotoPage(api: api, photos: photos, first: first),
      ),
    );

/// The details beside a large photo, if there is one.
class _DialogDetails extends StatelessWidget {
  const _DialogDetails({
    required this.record,
    required this.api,
    required this.details,
  });

  final Record record;
  final Api api;
  final Widget Function(BuildContext, {bool photos, double inset}) details;

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    // The window may have been narrowed since.
    final beside = record.photos.isNotEmpty && window.width >= _wide;
    final details = Stack(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 20),
          child: this.details(context, photos: !beside, inset: 40),
        ),
        const Positioned(top: 8, right: 8, child: CloseButton()),
      ],
    );
    if (!beside) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: details,
      );
    }
    return SizedBox(
      width: 1080,
      height: (window.height * 0.85).clamp(0, 720),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 3, child: _LargePhotos(api, record.photos)),
          Expanded(flex: 2, child: details),
        ],
      ),
    );
  }
}

/// One photo, large, over the others to choose from.
class _LargePhotos extends StatefulWidget {
  const _LargePhotos(this.api, this.photos);

  final Api api;
  final List<int> photos;

  @override
  State<_LargePhotos> createState() => _LargePhotosState();
}

class _LargePhotosState extends State<_LargePhotos> {
  int _chosen = 0;

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final photos = widget.photos;
    // There may be fewer than when it was chosen.
    final shown = _chosen.clamp(0, photos.length - 1);
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLowest,
      child: Column(
        children: [
          Expanded(
            child: Tooltip(
              message: 'View full size',
              child: InkWell(
                onTap: () => openPhotos(context, api, photos, shown),
                child: SizedBox.expand(
                  child: Photo(api, photos[shown], fit: BoxFit.contain),
                ),
              ),
            ),
          ),
          if (photos.length > 1)
            SizedBox(
              height: 88,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(8),
                itemCount: photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => Semantics(
                  label: 'Photo ${i + 1}',
                  selected: i == shown,
                  child: InkWell(
                    onTap: () => setState(() => _chosen = i),
                    child: Container(
                      width: 72,
                      foregroundDecoration: BoxDecoration(
                        border: i == shown
                            ? Border.all(color: colors.primary, width: 3)
                            : null,
                      ),
                      child: Photo(api, photos[i]),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Everything about [record], and what can be done to it.
class RecordDetails extends StatelessWidget {
  const RecordDetails({
    super.key,
    required this.record,
    required this.inventory,
    required this.api,
    required this.suggestion,
    this.suggesting = false,
    this.suggestFailure,
    this.onRetrySuggestion,
    required this.onAction,
    required this.onOpen,
    this.nameOf,
    this.strip = true,
    this.inset = 0,
    this.contents = true,
    this.inPlace = false,
    this.here,
  });

  final Record record;
  final Inventory inventory;
  final Api api;
  final Suggestion? suggestion;

  /// The AI is working on one, or on a newer one.
  final bool suggesting;

  /// Why it couldn't make one.
  final String? suggestFailure;
  final VoidCallback? onRetrySuggestion;
  final void Function(RecordAction) onAction;

  /// A record's display name, so a blank child can show the AI's suggested
  /// title instead of its reference number. Defaults to [Record.name].
  final String Function(Record)? nameOf;

  /// Follows a link. Null when already inside the record.
  final void Function(Query)? onOpen;

  /// Whether to show its photos, in a strip.
  final bool strip;

  /// Whether to list what is inside.
  final bool contents;

  /// Whether it is already showing among what is around it.
  final bool inPlace;

  /// The name of the container showing, if the record can be moved there.
  final String? here;

  /// Kept clear of the name, for a close button.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final children = inventory.childrenOf(record.id);
    final facts = recordFacts(record);
    final scores = [
      if (record.textScore case final s?) 'text ${(s * 100).round()}%',
      if (record.photoScore case final s?) 'photo ${(s * 100).round()}%',
      if (record.suggestionScore case final s?)
        'suggestion ${(s * 100).round()}%',
    ];
    final suggested = theme.textTheme.bodyMedium?.copyWith(
      fontStyle: FontStyle.italic,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final onOpen = this.onOpen;
    Widget action(
      RecordAction action,
      IconData icon,
      String label, [
      String? key,
    ]) => ActionChip(
      avatar: Icon(icon),
      label: Text(label),
      tooltip: key == null || !hasKeyboard ? null : 'Key: $key',
      onPressed: () => onAction(action),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        children: [
          Padding(
            padding: EdgeInsets.only(right: inset),
            child: Text(record.name, style: theme.textTheme.titleLarge),
          ),
          if (facts.isNotEmpty) Text(facts),
          Text(
            'In ${pathOf(inventory.containersOf(record.id))}',
            style: theme.textTheme.bodySmall,
          ),
          if (scores.isNotEmpty)
            Text(
              'Match: ${scores.join(', ')}',
              style: theme.textTheme.bodySmall,
            ),
          if (suggestion case final suggestion?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'AI suggests: ${[suggestion.title, suggestion.description].where((s) => s.isNotEmpty).join('. ')}${suggesting ? ' (generating again…)' : ''}',
                style: suggested,
              ),
            )
          else if (suggesting)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Pulse(
                child: Text('The AI is looking at it…', style: suggested),
              ),
            ),
          if (suggestFailure case final why?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'The AI failed: $why',
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                  if (onRetrySuggestion != null)
                    TextButton(
                      onPressed: onRetrySuggestion,
                      child: const Text('Retry'),
                    ),
                ],
              ),
            ),
          if ((record.description ?? '').trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SelectableText(record.description!.trim()),
            ),
          if (strip && record.photos.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SizedBox(
                height: 200,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: record.photos.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 200,
                      child: InkWell(
                        onTap: () => openPhotos(context, api, record.photos, i),
                        child: Photo(api, record.photos[i]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (onOpen != null) ...[
                  // Even when empty, as that is where to add to it.
                  FilledButton.icon(
                    onPressed: () => onOpen({'r': '${record.id}'}),
                    icon: const Icon(Icons.folder_open),
                    label: const Text('Open'),
                  ),
                  if (children.isEmpty && !inPlace)
                    FilledButton.tonalIcon(
                      onPressed: () => onOpen(inventory.linkTo(record)),
                      icon: const Icon(Icons.my_location),
                      label: const Text('Show in place'),
                    ),
                ],
                if (here case final here?)
                  action(
                    RecordAction.moveHere,
                    Icons.move_to_inbox,
                    'Move to $here',
                    'Shift+M',
                  ),
                if (canFindByCamera)
                  action(
                    RecordAction.find,
                    Icons.view_in_ar,
                    'Find with camera',
                  ),
                action(RecordAction.edit, Icons.edit_outlined, 'Edit', 'E'),
                action(
                  RecordAction.move,
                  Icons.drive_file_move_outline,
                  'Move',
                  'M',
                ),
                if (canTakePhoto) ...[
                  action(
                    RecordAction.addPhoto,
                    Icons.add_a_photo_outlined,
                    'Add photo',
                    'P',
                  ),
                  action(
                    RecordAction.photoInside,
                    Icons.photo_camera_outlined,
                    'Photo of new item inside',
                    'Shift+C',
                  ),
                ],
                action(
                  RecordAction.addInside,
                  Icons.add,
                  'New item inside',
                  'Shift+N',
                ),
                if (record.photos.isNotEmpty)
                  action(
                    RecordAction.similar,
                    Icons.image_search,
                    'Find similar',
                    'Shift+S',
                  ),
                action(
                  RecordAction.delete,
                  Icons.delete_outline,
                  'Delete',
                  'D',
                ),
              ],
            ),
          ),
          if (contents && children.isNotEmpty) ...[
            Text('Contains', style: theme.textTheme.titleSmall),
            for (final c in children)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  inventory.childrenOf(c.id).isEmpty
                      ? Icons.label_outline
                      : Icons.inventory_2_outlined,
                ),
                title: Text((nameOf ?? (r) => r.name)(c)),
                subtitle: recordFacts(c).isEmpty ? null : Text(recordFacts(c)),
                onTap: onOpen == null
                    ? null
                    : () => onOpen(inventory.linkTo(c)),
              ),
          ],
        ],
      ),
    );
  }
}

/// [details] under its photos, for beside a list.
class DetailsPane extends StatelessWidget {
  const DetailsPane({super.key, required this.details});

  /// Without its own strip of photos.
  final RecordDetails details;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (details.record.photos.isNotEmpty)
        Expanded(child: _LargePhotos(details.api, details.record.photos)),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Align(alignment: Alignment.topLeft, child: details),
        ),
      ),
    ],
  );
}
