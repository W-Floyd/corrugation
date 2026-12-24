import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'finder_page.dart';
import 'settings.dart';
import 'settings_page.dart';
import 'sign_in.dart';

/// The Corrugation site in a webview.
class BrowsePage extends StatefulWidget {
  const BrowsePage({
    super.key,
    required this.settings,
    required this.onSettings,
  });

  final Settings settings;
  final Future<void> Function(Settings) onSettings;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  late final WebViewController _web;
  String? _error;

  late final StreamSubscription<Uri> _links;
  SignIn? _signIn;

  /// Set once the user chooses to sign in inside the webview instead.
  bool _signInHere = false;

  Uri get _server => widget.settings.server;

  @override
  void initState() {
    super.initState();
    _links = AppLinks().uriLinkStream.listen(_onLink);
    _web = WebViewController(onPermissionRequest: _onPermissionRequest)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => setState(() => _error = null),
          onWebResourceError: (e) {
            if (e.isForMainFrame ?? false) {
              setState(() => _error = e.description);
            }
          },
          onNavigationRequest: _onNavigation,
        ),
      )
      ..loadRequest(_server);
    if (_web.platform case final AndroidWebViewController android) {
      android.setOnShowFileSelector(_pickFiles);
    }
  }

  @override
  void dispose() {
    _links.cancel();
    super.dispose();
  }

  NavigationDecision _onNavigation(NavigationRequest request) {
    final url = Uri.tryParse(request.url);
    if (url == null || !(url.isScheme('http') || url.isScheme('https'))) {
      return NavigationDecision.prevent;
    }
    // The site leaving for its sign-in provider. Other hosts are fine: signing in here uses them.
    final signingIn =
        url.origin != _server.origin &&
        url.queryParameters['redirect_uri'] == '${_server.origin}/callback';
    if (signingIn && !_signInHere) {
      _signInWithBrowser(url);
      return NavigationDecision.prevent;
    }
    return NavigationDecision.navigate;
  }

  /// [siteUrl] is the site's own sign-in link, kept as the way out if the browser's doesn't work.
  Future<void> _signInWithBrowser(Uri siteUrl) async {
    void here() {
      _signIn = null;
      _signInHere = true;
      _web.loadRequest(siteUrl);
    }

    try {
      final signIn = _signIn = await SignIn.start(_server);
      // Neither mode names a browser, so Android uses the default one.
      final tab = await supportsLaunchMode(LaunchMode.inAppBrowserView);
      final opened = await launchUrl(
        signIn.authorizationUrl,
        mode: tab
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
      );
      if (!opened) throw SignInException('no browser available');
      _snack(
        'Continue in your browser',
        action: SnackBarAction(label: 'Sign in here', onPressed: here),
      );
    } catch (e) {
      _snack(
        'Sign-in failed: $e',
        action: SnackBarAction(label: 'Sign in here', onPressed: here),
      );
    }
  }

  Future<void> _onLink(Uri link) async {
    final signIn = _signIn;
    if (signIn == null || !signIn.owns(link)) return;
    _signIn = null;
    if (mounted) ScaffoldMessenger.of(context).clearSnackBars();
    try {
      final token = await signIn.finish(link);
      // The site reads its token from localStorage at load. As in _token, only on its own origin.
      final stored = await _web.runJavaScriptReturningResult(
        'location.origin === ${jsonEncode(_server.origin)}'
        ' && (localStorage.setItem("auth_token", ${jsonEncode(token)}), true)',
      );
      if ('$stored' != 'true') throw SignInException('the site is not open');
      await _web.loadRequest(_server);
    } catch (e) {
      _snack('Sign-in failed: $e');
    }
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
      _snack('Could not get a photo: $e');
      return [];
    }
  }

  void _snack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: action,
          duration: Duration(seconds: action == null ? 5 : 30),
        ),
      );
  }

  /// The site's session token. The page checks its own origin, so another site that happens to be
  /// showing can't supply one.
  Future<String?> _token() async {
    try {
      final result = await _web.runJavaScriptReturningResult(
        'location.origin === ${jsonEncode(_server.origin)}'
        ' ? localStorage.getItem("auth_token") : null',
      );
      // Android returns the value JSON-encoded.
      final value = jsonDecode('$result');
      return value is String && value.isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _openFinder() async {
    final token = await _token();
    if (!mounted) return;
    final link = await Navigator.push<Map<String, String>>(
      context,
      MaterialPageRoute(
        builder: (_) => FinderPage(settings: widget.settings, token: token),
      ),
    );
    if (link != null) {
      await _web.loadRequest(_server.replace(path: '/', queryParameters: link));
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (await _web.canGoBack()) {
        await _web.goBack();
      } else {
        await SystemNavigator.pop();
      }
    },
    child: Scaffold(
      body: SafeArea(
        bottom: false,
        child: _error == null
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
                      FilledButton(
                        onPressed: () => _web.loadRequest(_server),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
      ),
      bottomNavigationBar: BottomAppBar(
        height: 64,
        child: Row(
          children: [
            IconButton(
              tooltip: 'Home',
              icon: const Icon(Icons.home_outlined),
              onPressed: () => _web.loadRequest(_server),
            ),
            IconButton(
              tooltip: 'Reload',
              icon: const Icon(Icons.refresh),
              onPressed: () => _web.reload(),
            ),
            IconButton(
              tooltip: 'App settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => SettingsPage(
                    current: widget.settings,
                    onSave: widget.onSettings,
                  ),
                ),
              ),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: _openFinder,
              icon: const Icon(Icons.view_in_ar),
              label: const Text('Find'),
            ),
          ],
        ),
      ),
    ),
  );
}
