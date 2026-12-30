import 'package:flutter/material.dart';

import 'inventory.dart';
import 'record_store.dart';

/// Moves things into one container, and back.
class Mover extends ChangeNotifier {
  Mover(this.store, this.here) {
    store.addListener(notifyListeners);
  }

  final RecordStore store;

  /// The container's ID.
  final int here;

  /// Where each thing moved came from, the last one last.
  final _from = <int, int>{};
  final _moving = <int>{};
  final _problems = <int, String>{};
  bool _disposed = false;

  /// What has been moved, the last one first.
  Iterable<int> get moved => _from.keys.toList().reversed;

  /// As it is now, however old [r] is.
  Record _now(Record r) => store.inventory?[r.id] ?? r;

  bool canMove(Record r) =>
      !isMoving(r) &&
      store.inventory?[here] != null &&
      store.inventory!.canHold(here, r);

  bool isMoving(Record r) => _moving.contains(r.id);

  bool isHere(Record r) => _now(r).parentId == here;

  bool wasMoved(Record r) => isHere(r) && _from.containsKey(r.id);

  /// Why the last move of it failed.
  String? problem(Record r) => _problems[r.id];

  Future<void> bring(Record r) => _move(r, here);

  Future<void> undo(Record r) => _move(r, _from[r.id]!);

  Future<void> _move(Record r, int to) async {
    if (!_moving.add(r.id)) return;
    _problems.remove(r.id);
    notifyListeners();
    final from = _now(r).parentId ?? 0;
    try {
      await store.api.move(r.id, to);
      _from.remove(r.id);
      if (to == here) _from[r.id] = from;
      await store.reload();
    } catch (e) {
      _problems[r.id] = '$e';
    }
    _moving.remove(r.id);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Moves [record], or undoes that. Nothing if it can't be moved.
class MoveHere extends StatelessWidget {
  const MoveHere(this.mover, this.record, {super.key, required this.to});

  final Mover mover;
  final Record record;

  /// What the container is called.
  final String to;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: mover,
    builder: (context, _) => mover.isMoving(record)
        ? const SizedBox.square(
            dimension: 48,
            child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : mover.wasMoved(record)
        ? TextButton(
            onPressed: () => mover.undo(record),
            child: const Text('Undo'),
          )
        : mover.canMove(record)
        ? IconButton.filledTonal(
            tooltip: 'Move to $to',
            icon: const Icon(Icons.move_to_inbox),
            onPressed: () => mover.bring(record),
          )
        : const SizedBox.shrink(),
  );
}
