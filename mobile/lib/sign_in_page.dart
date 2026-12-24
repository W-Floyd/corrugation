import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'platform.dart';
import 'session.dart';
import 'sign_in.dart';

/// Shown until [session] is ready.
class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.session, this.onChangeServer});

  final Session session;
  final VoidCallback? onChangeServer;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  StreamSubscription<Uri>? _links;
  SignIn? _signIn;
  final _username = TextEditingController();
  String? _message;

  Session get _session => widget.session;

  @override
  void initState() {
    super.initState();
    if (fixedServer == null) _links = AppLinks().uriLinkStream.listen(_onLink);
  }

  @override
  void dispose() {
    _links?.cancel();
    _username.dispose();
    super.dispose();
  }

  void _say(String? message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _withBrowser() async {
    if (signInOnSite()) return;
    try {
      final signIn = _signIn = await SignIn.start(_session.address);
      // Neither mode names a browser, so the system uses the default one.
      final opened = await launchUrl(
        signIn.authorizationUrl,
        mode: await supportsLaunchMode(LaunchMode.inAppBrowserView)
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
      );
      if (!opened) throw SignInException('no browser available');
      _say('Continue in your browser');
    } catch (e) {
      _say('Sign-in failed: $e');
    }
  }

  Future<void> _onLink(Uri link) async {
    final signIn = _signIn;
    if (signIn == null || !signIn.owns(link)) return;
    _signIn = null;
    try {
      await _session.signIn(await signIn.finish(link));
    } catch (e) {
      _say('Sign-in failed: $e');
    }
  }

  Future<void> _withUsername() async {
    final username = _username.text.trim();
    if (username.isEmpty) return;
    try {
      await _session.signIn(await _session.api.signInAs(username));
    } catch (e) {
      _say('Sign-in failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_session.state == SessionState.checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final reachable = _session.state != SessionState.unreachable;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(
                  'Corrugation',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                Text(_session.address.host, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                if (!reachable) ...[
                  Text(
                    'Can’t reach the server.\n${_session.error}',
                    textAlign: TextAlign.center,
                  ),
                  FilledButton(
                    onPressed: _session.start,
                    child: const Text('Retry'),
                  ),
                ] else ...[
                  FilledButton(
                    onPressed: _withBrowser,
                    child: const Text('Sign in'),
                  ),
                  if (hasSiteView)
                    TextButton(
                      onPressed: () => signInHere(context, _session),
                      child: const Text('Sign in without the browser'),
                    ),
                  if (_session.config.usernames)
                    TextField(
                      controller: _username,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: 'Or just a username',
                        suffixIcon: IconButton(
                          tooltip: 'Sign in with this username',
                          icon: const Icon(Icons.arrow_forward),
                          onPressed: _withUsername,
                        ),
                      ),
                      onSubmitted: (_) => _withUsername(),
                    ),
                ],
                if (_message != null)
                  Text(_message!, textAlign: TextAlign.center),
                if (widget.onChangeServer != null)
                  TextButton(
                    onPressed: widget.onChangeServer,
                    child: const Text('Change server'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
