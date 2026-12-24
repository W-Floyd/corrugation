import 'package:flutter/material.dart';

import 'inventory.dart';
import 'picker.dart';
import 'record_card.dart';

/// Picks where to move [record]. Pops with the container's ID, 0 being the top level.
class MovePage extends StatelessWidget {
  const MovePage({super.key, required this.record, required this.inventory});

  final Record record;
  final Inventory inventory;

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
    return Scaffold(
      appBar: AppBar(title: Text('Move ${record.name}')),
      body: SafeArea(
        child: Picker(
          hint: 'Name or number',
          find: (query) {
            final typed = query.trim().toLowerCase();
            final world = [
              if ('world'.contains(typed))
                choice(0, Icons.public, 'World', 'Top level'),
            ];
            return [
              if (typed.isEmpty) ...world,
              for (final r in inventory.homesFor(record, query))
                choice(
                  r.id,
                  inventory.childrenOf(r.id).isEmpty
                      ? Icons.label_outline
                      : Icons.inventory_2_outlined,
                  [
                    r.name,
                    recordFacts(r),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  pathOf(inventory.containersOf(r.id)),
                ),
              // Enter picks the first, and few who type a letter of it mean this.
              if (typed.isNotEmpty) ...world,
            ];
          },
        ),
      ),
    );
  }
}
