import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Something to pick; one that can't be has no [onPick].
typedef Choice = ({
  IconData icon,
  String title,
  String? subtitle,

  /// The key that does the same.
  String? hotkey,
  VoidCallback? onPick,
});

/// A search box over what it finds, worked by mouse, touch or keyboard.
class Picker extends StatefulWidget {
  const Picker({super.key, required this.hint, required this.find});

  final String hint;
  final List<Choice> Function(String query) find;

  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> {
  String _query = '';

  /// What Enter picks. Null until something is typed or an arrow pressed, so that Enter alone does
  /// nothing.
  int? _at;
  final _highlighted = GlobalKey();

  void _onText(String query) => setState(() {
    _query = query;
    _at = query.trim().isEmpty ? null : 0;
  });

  void _move(int by) {
    final found = widget.find(_query);
    var to = _at == null && by < 0 ? found.length : _at ?? -1;
    do {
      to += by;
      if (to < 0 || to >= found.length) return;
    } while (found[to].onPick == null);
    setState(() => _at = to);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _highlighted.currentContext;
      if (context == null) return;
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: by > 0
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  void _pick() {
    // Found anew: the last build may be from before the last letter typed.
    if (_at case final at?) {
      widget.find(_query).elementAtOrNull(at)?.onPick?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final found = widget.find(_query);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              autofocus: true,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onChanged: _onText,
              // Keeps the focus when there is nothing to pick.
              onEditingComplete: () {},
              onSubmitted: (_) => _pick(),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: widget.hint,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          Flexible(
            child: found.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(heightFactor: 1, child: Text('No matches')),
                  )
                : ListView.builder(
                    itemCount: found.length,
                    itemBuilder: (context, i) => KeyedSubtree(
                      key: i == _at ? _highlighted : null,
                      child: _tile(found[i], i == _at),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _tile(Choice c, bool highlighted) => ListTile(
    leading: Icon(c.icon),
    title: Text(c.title),
    subtitle: c.subtitle == null ? null : Text(c.subtitle!),
    trailing: c.hotkey == null
        ? null
        : Text(c.hotkey!, style: Theme.of(context).textTheme.labelMedium),
    enabled: c.onPick != null,
    selected: highlighted,
    selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
    onTap: c.onPick,
  );
}
