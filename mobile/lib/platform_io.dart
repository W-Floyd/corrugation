import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'place.dart';
import 'session.dart';
import 'site_page.dart';

void initPlatform() {}

/// The server, where there is no choice of one.
Uri? get fixedServer => null;

final canFindByCamera = Platform.isAndroid;

/// Whether the existing site can be shown, and signed in to, inside the app.
final hasSiteView = Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

// Kept per server, so a token can't reach a server it isn't from.
String _key(Uri server) => 'token:${server.origin}';

Future<String?> readToken(Uri server) =>
    SharedPreferencesAsync().getString(_key(server));

Future<void> writeToken(Uri server, String? token) => token == null
    ? SharedPreferencesAsync().remove(_key(server))
    : SharedPreferencesAsync().setString(_key(server), token);

/// Has the browser ask before leaving the page.
void warnOnLeaving(bool warn) {}

/// Leaves for the existing site's sign-in; false if there is none to leave for.
bool signInOnSite() => false;

/// Opens the existing site, for what this app can't do yet.
Future<void> openSite(
  BuildContext context,
  Session session, {
  String path = '/',
  Query query = const {},
}) async {
  final url = session.server.replace(
    path: path,
    queryParameters: query.isEmpty ? null : query,
  );
  if (!hasSiteView) {
    await launchUrl(url, mode: LaunchMode.externalApplication);
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SitePage(session: session, url: url),
    ),
  );
}

/// Signs in on the existing site inside the app, where passkeys don't work.
Future<void> signInHere(BuildContext context, Session session) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SitePage(
          session: session,
          url: session.server.replace(path: '/login'),
          signingIn: true,
        ),
      ),
    );
