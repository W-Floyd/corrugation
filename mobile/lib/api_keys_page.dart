import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'list_page.dart';

/// The user's API keys.
class ApiKeysPage extends StatefulWidget {
  const ApiKeysPage({super.key, required this.api, required this.server});

  final Api api;

  /// The server's normal address, for use elsewhere.
  final Uri server;

  @override
  State<ApiKeysPage> createState() => _ApiKeysPageState();
}

class _ApiKeysPageState extends State<ApiKeysPage> {
  final _name = TextEditingController();
  bool _readOnly = true;

  Api get _api => widget.api;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create(Future<bool> Function(Future<void> Function()) run) =>
      run(() async {
        final key = await _api.createKey(
          _name.text.trim(),
          readOnly: _readOnly,
        );
        _show(key);
        if (mounted) _name.clear();
      });

  /// This is the only chance to copy it, so it takes a button to close.
  Future<void> _show(String key) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Copy your key now'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              const Text('It won’t be shown again.'),
              SelectableText(
                key,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
              _Copy(key),
            ],
          ),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _sure(ApiKey key) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Revoke ${key.name}?'),
          content: const Text('Whatever uses it stops working.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Revoke'),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) => ListPage(
    title: 'API keys',
    load: _api.keys,
    build: (context, keys, run) {
      final dates = MaterialLocalizations.of(context);
      final docs = '${widget.server.replace(path: '/openapi.yaml')}';
      return [
        const Text(
          'A key lets a script or another program in as you. It is sent as '
          '“Authorization: Bearer” and the key.',
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          maxLength: 100,
          decoration: const InputDecoration(
            labelText: 'Name of the new key',
            hintText: 'Laptop script',
            border: OutlineInputBorder(),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Read-only'),
          subtitle: const Text('Can look, but not change anything'),
          value: _readOnly,
          onChanged: (on) => setState(() => _readOnly = on),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            onPressed: _name.text.trim().isEmpty ? null : () => _create(run),
            child: const Text('Create key'),
          ),
        ),
        const Divider(height: 32),
        if (keys.isEmpty) const Text('No keys yet'),
        for (final k in keys)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(k.name),
            subtitle: Text(
              [
                '${k.hint}… · ${k.readOnly ? 'Read-only' : 'Can change things'}',
                'Made ${dates.formatMediumDate(k.created.toLocal())} · '
                    '${switch (k.lastUsed?.toLocal()) {
                      final used? => 'last used ${dates.formatMediumDate(used)}',
                      null => 'never used',
                    }}',
              ].join('\n'),
            ),
            trailing: TextButton(
              onPressed: () async {
                if (await _sure(k)) await run(() => _api.revokeKey(k.id));
              },
              child: const Text('Revoke'),
            ),
          ),
        const Divider(height: 32),
        const Text('What programs can ask for (OpenAPI):'),
        SelectableText(docs),
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerLeft, child: _Copy(docs)),
      ];
    },
  );
}

class _Copy extends StatefulWidget {
  const _Copy(this.text);
  final String text;

  @override
  State<_Copy> createState() => _CopyState();
}

class _CopyState extends State<_Copy> {
  String _label = 'Copy';

  Future<void> _copy() async {
    String label;
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      label = 'Copied';
    } catch (_) {
      // Browsers don't let plain-http sites.
      label = 'Couldn’t copy: select it instead';
    }
    if (mounted) setState(() => _label = label);
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: _copy,
    icon: const Icon(Icons.copy),
    label: Text(_label),
  );
}
