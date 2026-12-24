import 'package:flutter/material.dart';

import 'inventory.dart';
import 'record_card.dart';

/// Picks where to move [record]. Pops with the container's ID, 0 being the top level.
class MovePage extends StatefulWidget {
  const MovePage({super.key, required this.record, required this.inventory});

  final Record record;
  final Inventory inventory;

  @override
  State<MovePage> createState() => _MovePageState();
}

class _MovePageState extends State<MovePage> {
  String _query = '';

  int get _now => widget.record.parentId ?? 0;

  @override
  Widget build(BuildContext context) {
    final homes = widget.inventory.homesFor(widget.record, _query);
    final world = 'world'.contains(_query.trim().toLowerCase());
    final count = homes.length + (world ? 1 : 0);
    return Scaffold(
      appBar: AppBar(title: Text('Move ${widget.record.name}')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                autofocus: true,
                autocorrect: false,
                textInputAction: TextInputAction.done,
                onChanged: (query) => setState(() => _query = query),
                onSubmitted: (query) {
                  // Only what was searched for, and not where it already is.
                  final first = widget.inventory
                      .homesFor(widget.record, query)
                      .firstOrNull
                      ?.id;
                  if (query.trim().isNotEmpty &&
                      first != null &&
                      first != _now) {
                    Navigator.pop(context, first);
                  }
                },
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Name or number',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Expanded(
              child: count == 0
                  ? const Center(child: Text('No matches'))
                  : ListView.builder(
                      itemCount: count,
                      itemBuilder: (context, i) {
                        if (world && i == 0) {
                          return _tile(0, Icons.public, 'World', 'Top level');
                        }
                        final r = homes[i - (world ? 1 : 0)];
                        final facts = recordFacts(r);
                        return _tile(
                          r.id,
                          widget.inventory.childrenOf(r.id).isEmpty
                              ? Icons.label_outline
                              : Icons.inventory_2_outlined,
                          facts.isEmpty ? r.name : '${r.name} · $facts',
                          pathOf(widget.inventory.containersOf(r.id)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(int id, IconData icon, String name, String path) => ListTile(
    leading: Icon(icon),
    title: Text(name),
    subtitle: Text(id == _now ? '$path · It is here now' : path),
    enabled: id != _now,
    onTap: () => Navigator.pop(context, id),
  );
}
