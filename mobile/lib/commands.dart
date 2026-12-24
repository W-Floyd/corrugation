import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'inventory.dart';
import 'picker.dart';
import 'record_card.dart';

/// A key, or a character however the keyboard's layout types it.
class Hotkey {
  const Hotkey(this.label, LogicalKeyboardKey this._key, {this.shift = false})
    : _character = null;
  const Hotkey.character(String this._character)
    : label = _character,
      _key = null,
      shift = false;

  final String label;
  final LogicalKeyboardKey? _key;
  final String? _character;
  final bool shift;

  bool accepts(KeyEvent event) => _character != null
      ? event.character == _character
      : event.logicalKey == _key &&
            HardwareKeyboard.instance.isShiftPressed == shift;
}

/// Something the keyboard and the command palette can do.
class Command {
  const Command(this.name, this.icon, this.run, [this.keys = const []]);

  final String name;
  final IconData icon;

  /// Null while it can't be done.
  final VoidCallback? run;
  final List<Hotkey> keys;
}

/// Whether there is likely a keyboard, so that its keys are worth mentioning.
bool get hasKeyboard => switch (defaultTargetPlatform) {
  TargetPlatform.macOS ||
  TargetPlatform.windows ||
  TargetPlatform.linux => true,
  _ => false,
};

/// [tip], with the key for it if there is likely a keyboard.
String withKey(String tip, String key) => hasKeyboard ? '$tip ($key)' : tip;

/// Has the user pick one of [commands] or a record to open, then does so.
Future<void> showCommands(
  BuildContext context, {
  required List<Command> commands,
  required Inventory inventory,
  required void Function(Record) onOpen,
}) async {
  final chosen = await showDialog<VoidCallback>(
    context: context,
    builder: (context) {
      Choice choice(
        IconData icon,
        String title,
        VoidCallback run, {
        String? subtitle,
        String? hotkey,
      }) => (
        icon: icon,
        title: title,
        subtitle: subtitle,
        hotkey: hotkey,
        onPick: () => Navigator.pop(context, run),
      );
      return Dialog(
        alignment: const Alignment(0, -0.5),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Flexible(
                child: Picker(
                  hint: 'Do something, or go to an item',
                  find: (query) {
                    final words = query.toLowerCase().split(' ');
                    return [
                      for (final c in commands)
                        if (c.run case final run?
                            when words.every(c.name.toLowerCase().contains))
                          choice(
                            c.icon,
                            c.name,
                            run,
                            hotkey: c.keys.map((k) => k.label).join(' or '),
                          ),
                      if (query.trim().isNotEmpty)
                        for (final r in inventory.search(query).take(20))
                          choice(
                            inventory.childrenOf(r.id).isEmpty
                                ? Icons.label_outline
                                : Icons.inventory_2_outlined,
                            r.name,
                            () => onOpen(r),
                            subtitle:
                                'In ${pathOf(inventory.containersOf(r.id))}',
                          ),
                    ];
                  },
                ),
              ),
              if (hasKeyboard)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'In the list, arrow keys highlight an item and Esc clears it.',
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
  chosen?.call();
}

/// Has the usual keys for it save the form in [child].
class SaveKeys extends StatelessWidget {
  const SaveKeys({super.key, required this.onSave, required this.child});

  /// Null while it can't be saved.
  final VoidCallback? onSave;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    void save() => onSave?.call();
    return CallbackShortcuts(
      bindings: {
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.keyS,
        ]) ...{
          SingleActivator(key, control: true): save,
          SingleActivator(key, meta: true): save,
        },
      },
      child: child,
    );
  }
}
