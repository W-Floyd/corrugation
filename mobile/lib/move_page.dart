import 'package:flutter/material.dart';

import 'inventory.dart';
import 'picker.dart';
import 'recent_homes.dart';
import 'record_card.dart';

/// Picks where to move [record]. Pops with the container's ID, 0 being the top level.
class MovePage extends StatelessWidget {
  const MovePage({
    super.key,
    required this.record,
    required this.inventory,
    this.scan,
  });

  final Record record;
  final Inventory inventory;

  /// Picks a container with the camera; null without one.
  final Future<int?> Function()? scan;

  Future<void> _scan(BuildContext context) async {
    final to = await scan!();
    if (to != null && context.mounted) Navigator.pop(context, to);
  }

  @override
  Widget build(BuildContext context) {
    final now = record.parentId ?? 0;
    Choice choice(int id, IconData icon, String name, String path) => (
      icon: icon,
      title: name,
      subtitle: id == now ? '$path · It is here now' : path,
      hotkey: null,
      onPick: id == now ? null : () => Navigator.pop(context, id),
    );
    Choice home(Record r, [IconData? icon]) => choice(
      r.id,
      icon ??
          (inventory.childrenOf(r.id).isEmpty
              ? Icons.label_outline
              : Icons.inventory_2_outlined),
      [r.name, recordFacts(r)].where((s) => s.isNotEmpty).join(' · '),
      pathOf(inventory.containersOf(r.id)),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text('Move ${record.name}'),
        actions: [
          if (scan != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                onPressed: () => _scan(context),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan label'),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Picker(
          hint: 'Name or number',
          find: (query) {
            final typed = query.trim().toLowerCase();
            final world = [
              if ('world'.contains(typed))
                choice(0, Icons.public, 'World', 'Top level'),
            ];
            final homes = inventory.homesFor(record, query);
            final recent = [
              if (typed.isEmpty)
                for (final id in recentHomes)
                  if (id != now) ...homes.where((r) => r.id == id),
            ];
            return [
              for (final r in recent) home(r, Icons.history),
              if (typed.isEmpty) ...world,
              for (final r in homes)
                if (!recent.contains(r)) home(r),
              // Enter picks the first, and few who type a letter of it mean this.
              if (typed.isNotEmpty) ...world,
            ];
          },
        ),
      ),
    );
  }
}
