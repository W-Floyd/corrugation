import 'package:flutter/material.dart';

import 'api.dart';
import 'inventory.dart';
import 'new_photo.dart';
import 'photo.dart';
import 'place.dart';
import 'record_card.dart';

/// What can be done to a record.
enum RecordAction {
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
}) => showModalBottomSheet<Query>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) {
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
          Text(record.name, style: theme.textTheme.titleLarge),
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
          if (suggestion != null)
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
          if (record.photos.isNotEmpty)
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
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => PhotoPage(
                              api: api,
                              photos: record.photos,
                              first: i,
                            ),
                          ),
                        ),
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
  },
);
