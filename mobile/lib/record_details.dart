import 'package:flutter/material.dart';

import 'api.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'place.dart';
import 'platform.dart';
import 'record_card.dart';

/// What can be done to a record.
enum RecordAction {
  find,
  edit,
  move,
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
  Suggestion? suggestion,
  required void Function(RecordAction) onAction,
}) {
  final details = _Details(
    record: record,
    inventory: inventory,
    api: api,
    suggestion: suggestion,
    onAction: onAction,
  );
  return MediaQuery.sizeOf(context).width < _wide
      ? showModalBottomSheet<Query>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (_) => details,
        )
      : showDialog<Query>(
          context: context,
          builder: (_) => Dialog(
            clipBehavior: Clip.antiAlias,
            child: _DialogDetails(details),
          ),
        );
}

/// Where a sheet at the bottom edge stops making sense.
const _wide = 720.0;

void _openPhoto(BuildContext context, Api api, List<int> photos, int first) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PhotoPage(api: api, photos: photos, first: first),
      ),
    );

/// The details beside a large photo, if there is one.
class _DialogDetails extends StatefulWidget {
  const _DialogDetails(this.details);

  final _Details details;

  @override
  State<_DialogDetails> createState() => _DialogDetailsState();
}

class _DialogDetailsState extends State<_DialogDetails> {
  int _shown = 0;

  @override
  Widget build(BuildContext context) {
    final photos = widget.details.record.photos;
    final window = MediaQuery.sizeOf(context);
    // The window may have been narrowed since.
    final beside = photos.isNotEmpty && window.width >= _wide;
    final details = Stack(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 20),
          child: widget.details.copyWith(photos: !beside, inset: 40),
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
          Expanded(flex: 3, child: _photos(context, photos)),
          Expanded(flex: 2, child: details),
        ],
      ),
    );
  }

  Widget _photos(BuildContext context, List<int> photos) {
    final api = widget.details.api;
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLowest,
      child: Column(
        children: [
          Expanded(
            child: Tooltip(
              message: 'View full size',
              child: InkWell(
                onTap: () => _openPhoto(context, api, photos, _shown),
                child: SizedBox.expand(
                  child: Photo(api, photos[_shown], fit: BoxFit.contain),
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
                  selected: i == _shown,
                  child: InkWell(
                    onTap: () => setState(() => _shown = i),
                    child: Container(
                      width: 72,
                      foregroundDecoration: BoxDecoration(
                        border: i == _shown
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

class _Details extends StatelessWidget {
  const _Details({
    required this.record,
    required this.inventory,
    required this.api,
    required this.suggestion,
    required this.onAction,
    this.photos = true,
    this.inset = 0,
  });

  final Record record;
  final Inventory inventory;
  final Api api;
  final Suggestion? suggestion;
  final void Function(RecordAction) onAction;
  final bool photos;

  /// Kept clear of the name, for a close button.
  final double inset;

  _Details copyWith({required bool photos, required double inset}) => _Details(
    record: record,
    inventory: inventory,
    api: api,
    suggestion: suggestion,
    onAction: onAction,
    photos: photos,
    inset: inset,
  );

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
    Widget action(RecordAction action, IconData icon, String label) =>
        ActionChip(
          avatar: Icon(icon),
          label: Text(label),
          onPressed: () {
            Navigator.pop(context);
            onAction(action);
          },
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
                'AI suggests: ${[suggestion.title, suggestion.description].where((s) => s.isNotEmpty).join('. ')}',
                style: suggested,
              ),
            ),
          if ((record.description ?? '').trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SelectableText(record.description!.trim()),
            ),
          if (photos && record.photos.isNotEmpty)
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
                        onTap: () => _openPhoto(context, api, record.photos, i),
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
                FilledButton.icon(
                  onPressed: () =>
                      Navigator.pop(context, inventory.linkTo(record)),
                  icon: Icon(
                    children.isEmpty ? Icons.my_location : Icons.folder_open,
                  ),
                  label: Text(children.isEmpty ? 'Show in place' : 'Open'),
                ),
                if (canFindByCamera)
                  action(
                    RecordAction.find,
                    Icons.view_in_ar,
                    'Find with camera',
                  ),
                action(RecordAction.edit, Icons.edit_outlined, 'Edit'),
                action(
                  RecordAction.move,
                  Icons.drive_file_move_outline,
                  'Move',
                ),
                if (canTakePhoto) ...[
                  action(
                    RecordAction.addPhoto,
                    Icons.add_a_photo_outlined,
                    'Add photo',
                  ),
                  action(
                    RecordAction.photoInside,
                    Icons.photo_camera_outlined,
                    'Photo of new item inside',
                  ),
                ],
                action(RecordAction.addInside, Icons.add, 'New item inside'),
                if (record.photos.isNotEmpty)
                  action(
                    RecordAction.similar,
                    Icons.image_search,
                    'Find similar',
                  ),
                action(RecordAction.delete, Icons.delete_outline, 'Delete'),
              ],
            ),
          ),
          if (children.isNotEmpty) ...[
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
                title: Text(c.name),
                subtitle: recordFacts(c).isEmpty ? null : Text(recordFacts(c)),
                onTap: () => Navigator.pop(context, inventory.linkTo(c)),
              ),
          ],
        ],
      ),
    );
  }
}
