import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'inventory.dart';

/// Lets a mouse drag [record] somewhere else. A finger scrolls instead.
class RecordDrag extends Draggable<Record> {
  RecordDrag({
    super.key,
    required Record record,
    super.onDragStarted,
    required super.child,
  }) : super(
         data: record,
         dragAnchorStrategy: pointerDragAnchorStrategy,
         feedback: _Label(record.name),
         childWhenDragging: Opacity(opacity: 0.4, child: child),
       );

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _MouseDrag()..onStart = onStart;
}

/// What follows the pointer.
class _Label extends StatelessWidget {
  const _Label(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(12, 12),
    child: Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    ),
  );
}

class _MouseDrag extends MultiDragGestureRecognizer {
  _MouseDrag()
    : super(
        debugOwner: null,
        supportedDevices: const {PointerDeviceKind.mouse},
        allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
      );

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _MouseDragState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'mouse drag';
}

class _MouseDragState extends MultiDragPointerState {
  _MouseDragState(super.initialPosition, super.kind, super.gestureSettings);

  /// Flutter's own is one pixel, which makes drags of unsteady clicks.
  static const _slop = 6.0;

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > _slop) resolve(GestureDisposition.accepted);
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) =>
      starter(initialPosition);
}

/// Somewhere to drop records: into [id], 0 being the top level.
class RecordTarget extends StatelessWidget {
  const RecordTarget({
    super.key,
    required this.id,
    required this.inventory,
    required this.onDrop,
    required this.builder,
  });

  final int id;
  final Inventory inventory;
  final void Function(Record record, int into) onDrop;

  /// [over] is whether one is being held over it that can go in.
  final Widget Function(BuildContext context, bool over) builder;

  @override
  Widget build(BuildContext context) => DragTarget<Record>(
    onWillAcceptWithDetails: (d) => inventory.canHold(id, d.data),
    onAcceptWithDetails: (d) => onDrop(d.data, id),
    builder: (context, over, _) => builder(context, over.isNotEmpty),
  );
}
