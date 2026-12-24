import 'package:flutter/material.dart';

import 'api.dart';
import 'inventory.dart';
import 'photo.dart';
import 'place.dart';
import 'record_card.dart';

/// Shows everything about [record]; completes with the link to follow, if one was chosen.
Future<Query?> showRecordDetails(
  BuildContext context, {
  required Record record,
  required Inventory inventory,
  required Api api,
  required VoidCallback onEdit,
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
              children: [
                FilledButton.icon(
                  onPressed: () =>
                      Navigator.pop(context, inventory.linkTo(record)),
                  icon: Icon(
                    children.isEmpty ? Icons.my_location : Icons.folder_open,
                  ),
                  label: Text(children.isEmpty ? 'Show in place' : 'Open'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    onEdit();
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Edit on site'),
                ),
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
