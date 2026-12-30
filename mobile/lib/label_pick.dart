import 'inventory.dart';
import 'label_link.dart';

/// Something to pick a label for with the camera.
class LabelPick {
  const LabelPick({
    required this.title,
    required this.hint,
    required this.choose,
  });

  /// The container to move [moving] to, by its ID.
  LabelPick.home(Record moving)
    : this(
        title: 'Move ${moving.name}',
        hint: 'Tap the box to move it to',
        choose: (inventory, link, box) {
          if (box == null) return (value: null, why: 'No item has this label');
          if (inventory.canHold(box.id, moving)) {
            return (value: box.id, why: null);
          }
          return (
            value: null,
            why: box.id == moving.id
                ? 'That is ${moving.name} itself'
                : inventory[moving.id]?.parentId == box.id
                ? '${moving.name} is in ${box.name} already'
                : '${box.name} is inside ${moving.name}',
          );
        },
      );

  /// What to move to [here], by its ID.
  LabelPick.bring(Record here)
    : this(
        title: 'Move to ${here.name}',
        hint: 'Tap the label of what to move',
        choose: (inventory, link, found) {
          if (found == null) {
            return (value: null, why: 'No item has this label');
          }
          if (inventory.canHold(here.id, found)) {
            return (value: found.id, why: null);
          }
          return (
            value: null,
            why: found.id == here.id
                ? 'That is ${here.name} itself'
                : inventory[found.id]?.parentId == here.id
                ? '${found.name} is in ${here.name} already'
                : '${here.name} is inside ${found.name}',
          );
        },
      );

  /// The reference number to give [record], or a new item.
  LabelPick.number(Record? record)
    : this(
        title: 'Number ${record?.name ?? 'the new item'}',
        hint: 'Tap the label stuck on it',
        choose: (inventory, link, labelled) => switch (link.written) {
          null => (value: null, why: 'This label has no reference number'),
          final ref when labelled != null && labelled.id != record?.id => (
            value: null,
            why: '$ref is the label of ${labelled.name} already',
          ),
          final ref => (value: ref, why: null),
        },
      );

  final String title;
  final String hint;

  /// What picking a label gives, or why it can't be picked. The record is the one it leads to.
  final ({Object? value, String? why}) Function(Inventory, LabelLink, Record?)
  choose;
}
