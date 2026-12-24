import 'inventory.dart';
import 'label_link.dart';

/// Where in the site a link points: the site's own query parameters, plus `q` for a search.
typedef Query = Map<String, String>;

/// What a [Query] shows.
class Place {
  const Place({this.container, this.selected, this.missing});

  /// Null at the top level.
  final Record? container;
  final Record? selected;

  /// What the link named, if there is no such record.
  final String? missing;

  int get id => container?.id ?? 0;
}

/// Reads a link the way RecordsView.vue does: `i`, then `r` or legacy `record`, then `l`.
Place resolvePlace(Query query, Inventory inventory) {
  Record? byId(String id) => inventory[int.tryParse(id) ?? -1];

  final item = query['i'] ?? '';
  final selected = byId(item);
  if (selected != null) {
    return Place(
      container: inventory[selected.parentId ?? 0],
      selected: selected,
    );
  }

  final id = query['r'] ?? query['record'] ?? '';
  final ref = query['l'] ?? '';
  if (id.isNotEmpty && id != '0') {
    final container = byId(id);
    return Place(
      container: container,
      missing: container == null
          ? '#$id'
          : item.isEmpty
          ? null
          : '#$item',
    );
  }
  if (item.isNotEmpty) return Place(missing: '#$item');
  if (id.isEmpty && normalizeRef(ref).isNotEmpty) {
    final container = inventory.resolve(LabelLink.ref(normalizeRef(ref)));
    return Place(
      container: container,
      missing: container == null ? ref.trim() : null,
    );
  }
  return const Place();
}
