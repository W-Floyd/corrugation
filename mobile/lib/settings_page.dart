import 'package:flutter/material.dart';

import 'platform.dart';
import 'settings.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.current,
    this.address,
    required this.onSave,
  });

  final Settings? current;

  /// Where the server is being reached now.
  final Uri? address;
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

  late final _wifi = TextEditingController(
    text: widget.current?.lan?.wifi ?? '',
  );
  late final _lan = TextEditingController(
    text: '${widget.current?.lan?.server ?? ''}',
  );
  String? _wifiProblem;

  @override
  void dispose() {
    _wifi.dispose();
    _lan.dispose();
    _server.dispose();
    _labelSite.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final navigator = Navigator.of(context);
    // Kept as typed: names may begin or end with spaces.
    final wifi = _wifi.text;
    final lan = parseSite(_lan.text);
    if (lan != null) {
      final problem = await askToReadWifi();
      if (!mounted) return;
      setState(() => _wifiProblem = problem);
      if (problem != null) return;
    }
    await widget.onSave(
      Settings(
        server: parseSite(_server.text)!,
        labelSite: parseSite(_labelSite.text),
        lan: lan == null ? null : (wifi: wifi, server: lan),
      ),
    );
    if (navigator.canPop()) navigator.pop();
  }

  Future<void> _useThisWifi() async {
    final (:name, :problem) = await readWifi();
    if (!mounted) return;
    setState(() => _wifiProblem = problem);
    if (name != null) _wifi.text = name;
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
          if (canReadWifi) ...[
            const SizedBox(height: 32),
            Text(
              'On your own Wi-Fi (optional)',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _wifi,
              autocorrect: false,
              forceErrorText: _wifiProblem,
              decoration: InputDecoration(
                labelText: 'Wi-Fi name',
                errorMaxLines: 3,
                suffixIcon: TextButton(
                  onPressed: _useThisWifi,
                  child: const Text('Use current'),
                ),
              ),
              onChanged: (_) => setState(() => _wifiProblem = null),
              validator: (v) => (v ?? '').isEmpty && _lan.text.trim().isNotEmpty
                  ? 'Enter the Wi-Fi to use that address on'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _lan,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Server address there',
                hintText: 'http://192.168.1.10:8083',
                helperText:
                    'With http, a network faking that Wi-Fi’s name could '
                    'steal your sign-in; https prevents it',
                helperMaxLines: 3,
              ),
              validator: (v) =>
                  parseSite(v ?? '') == null &&
                      ((v ?? '').trim().isNotEmpty || _wifi.text.isNotEmpty)
                  ? 'Enter a web address'
                  : null,
            ),
          ],
          const SizedBox(height: 24),
          if (widget.address case final address?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text('Now using $address'),
            ),
          FilledButton(onPressed: _submit, child: const Text('Save')),
        ],
      ),
    ),
  );
}
