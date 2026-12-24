import 'package:flutter/material.dart';

import 'browse_page.dart';
import 'settings.dart';
import 'settings_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(CorrugationApp(initial: await Settings.load()));
}

class CorrugationApp extends StatefulWidget {
  const CorrugationApp({super.key, this.initial});

  final Settings? initial;

  @override
  State<CorrugationApp> createState() => _CorrugationAppState();
}

class _CorrugationAppState extends State<CorrugationApp> {
  late Settings? _settings = widget.initial;

  Future<void> _save(Settings settings) async {
    await settings.save();
    setState(() => _settings = settings);
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    ThemeData theme(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF3B82F6),
        brightness: b,
      ),
    );
    return MaterialApp(
      title: 'Corrugation',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: settings == null
          ? SettingsPage(onSave: _save)
          : BrowsePage(
              key: ValueKey(settings.server),
              settings: settings,
              onSettings: _save,
            ),
    );
  }
}
