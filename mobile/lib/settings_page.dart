import 'package:flutter/material.dart';

import 'settings.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.current, required this.onSave});

  final Settings? current;
  final Future<void> Function(Settings) onSave;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _form = GlobalKey<FormState>();
  late final _server = TextEditingController(
    text: '${widget.current?.server ?? ''}',
  );
  late final _labelSite = TextEditingController(
    text: '${widget.current?.labelSite ?? ''}',
  );

  @override
  void dispose() {
    _server.dispose();
    _labelSite.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final navigator = Navigator.of(context);
    await widget.onSave(
      Settings(
        server: parseSite(_server.text)!,
        labelSite: parseSite(_labelSite.text),
      ),
    );
    if (navigator.canPop()) navigator.pop();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Corrugation')),
    body: Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          TextFormField(
            controller: _server,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Server address',
              hintText: 'https://corrugation.example.com',
            ),
            validator: (v) =>
                parseSite(v ?? '') == null ? 'Enter a web address' : null,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _labelSite,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Address on labels (optional)',
              helperText: 'Only if printed labels use a different address',
            ),
            validator: (v) =>
                (v ?? '').trim().isNotEmpty && parseSite(v!) == null
                ? 'Enter a web address'
                : null,
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: _submit, child: const Text('Save')),
        ],
      ),
    ),
  );
}
