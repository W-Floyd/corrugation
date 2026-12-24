import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'session.dart';

/// The existing site in a webview, signed in as [session] is.
class SitePage extends StatefulWidget {
  const SitePage({
    super.key,
    required this.session,
    required this.url,
    this.signingIn = false,
  });

  final Session session;
  final Uri url;

  /// Signs in here, then hands the token to [session] and closes.
  final bool signingIn;

  @override
  State<SitePage> createState() => _SitePageState();
}

class _SitePageState extends State<SitePage> {
  late final WebViewController _web;
  String? _error;

  /// Null once the site itself is loading.
  Completer<void>? _origin = Completer();
  bool _closing = false;

  /// Fixed for as long as the page is open, unlike the session's address.
  late final _server = Uri.parse(widget.url.origin);

  @override
  void initState() {
    super.initState();
    _web = WebViewController(onPermissionRequest: _onPermissionRequest)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            final origin = _origin;
            if (origin != null && !origin.isCompleted) origin.complete();
            _takeToken();
          },
          onUrlChange: (_) => _takeToken(),
          onWebResourceError: (e) {
            if (e.isForMainFrame ?? false) {
              setState(() => _error = e.description);
            }
          },
          onNavigationRequest: _onNavigation,
        ),
      );
    if (_web.platform case final AndroidWebViewController android) {
      android.setOnShowFileSelector(_pickFiles);
    }
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    // The site reads its token from localStorage as it loads, so store that from a plain page of
    // the same origin first.
    final origin = _origin = Completer();
    await _web.loadRequest(_server.replace(path: '/api/auth/config'));
    await origin.future;
    if (!mounted || _error != null) return;
    _origin = null;
    final token = widget.signingIn ? null : widget.session.token;
    await _onSite(
      token == null
          ? 'localStorage.removeItem("auth_token")'
          : 'localStorage.setItem("auth_token", ${jsonEncode(token)})',
    );
    await _web.loadRequest(widget.url);
  }

  /// Runs [script] only if the page showing is the server's own, so that no other site can receive
  /// or supply a token.
  Future<Object?> _onSite(String script) => _web.runJavaScriptReturningResult(
    'location.origin === ${jsonEncode(_server.origin)} ? ($script) : null',
  );

  NavigationDecision _onNavigation(NavigationRequest request) {
    final url = Uri.tryParse(request.url);
    if (url == null || !(url.isScheme('http') || url.isScheme('https'))) {
      return NavigationDecision.prevent;
    }
    // The site leaving for its sign-in provider: its token is no longer good, so ours isn't either.
    final signingIn =
        url.origin != _server.origin &&
        url.queryParameters['redirect_uri'] == '${_server.origin}/callback';
    if (signingIn && !widget.signingIn) {
      _close();
      widget.session.signOut();
      return NavigationDecision.prevent;
    }
    return NavigationDecision.navigate;
  }

  Future<void> _takeToken() async {
    if (!widget.signingIn || _origin != null || _closing) return;
    String? token;
    try {
      final result = await _onSite('localStorage.getItem("auth_token")');
      // Android returns the value JSON-encoded, others as it is.
      token = Platform.isAndroid
          ? jsonDecode('$result') as String?
          : result as String?;
    } catch (_) {
      return;
    }
    if (token == null || token.isEmpty || token == '<null>' || _closing) return;
    _close();
    await widget.session.signIn(token);
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.pop(context);
  }

  Future<void> _onPermissionRequest(WebViewPermissionRequest request) async {
    final camera = request.types.every(
      (t) => t == WebViewPermissionResourceType.camera,
    );
    if (camera && await _onServer() && await _cameraGranted()) {
      await request.grant();
    } else {
      await request.deny();
    }
  }

  Future<bool> _onServer() async {
    final url = Uri.tryParse(await _web.currentUrl() ?? '');
    return url != null && url.hasAuthority && url.origin == _server.origin;
  }

  Future<bool> _cameraGranted() async =>
      (await Permission.camera.request()).isGranted;

  Future<List<String>> _pickFiles(FileSelectorParams params) async {
    final source = params.isCaptureEnabled
        ? ImageSource.camera
        : await showModalBottomSheet<ImageSource>(
            context: context,
            builder: (context) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.photo_camera),
                    title: const Text('Take photo'),
                    onTap: () => Navigator.pop(context, ImageSource.camera),
                  ),
                  ListTile(
                    leading: const Icon(Icons.photo_library),
                    title: const Text('Choose photos'),
                    onTap: () => Navigator.pop(context, ImageSource.gallery),
                  ),
                ],
              ),
            ),
          );
    if (source == null) return [];
    try {
      final picker = ImagePicker();
      final files =
          source == ImageSource.gallery &&
              params.mode == FileSelectorMode.openMultiple
          ? await picker.pickMultiImage()
          : [?await picker.pickImage(source: source)];
      return [for (final f in files) File(f.path).uri.toString()];
    } catch (e) {
      // Must still answer, or the page's file input stays stuck.
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not get a photo: $e')));
      }
      return [];
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) async {
      if (popped) return;
      final url = Uri.tryParse(await _web.currentUrl() ?? '');
      // Behind the first page is only the one that stored the token.
      final atStart = url == widget.url || _error != null;
      if (!atStart && await _web.canGoBack()) {
        await _web.goBack();
      } else {
        _close();
      }
    },
    child: Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close),
          onPressed: _close,
        ),
        title: Text(_server.host),
        titleTextStyle: Theme.of(context).textTheme.titleSmall,
        actions: [
          IconButton(
            tooltip: 'Reload',
            icon: const Icon(Icons.refresh),
            onPressed: () => _error == null ? _web.reload() : _load(),
          ),
        ],
      ),
      body: _error == null
          ? WebViewWidget(controller: _web)
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Can’t load ${_server.host}\n$_error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _load, child: const Text('Retry')),
                  ],
                ),
              ),
            ),
    ),
  );
}
