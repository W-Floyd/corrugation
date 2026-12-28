import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:web/web.dart' as web;

import 'label_camera.dart';
import 'label_camera_web.dart';
import 'place.dart';
import 'session.dart';
import 'upload_files.dart';
import 'webcam.dart';
import 'webcam_web.dart';

void initPlatform() => usePathUrlStrategy();

/// The server, where there is no choice of one.
Uri? get fixedServer => Uri.parse(web.window.location.origin);

/// Browsers only give out cameras over https, or on this computer.
final hasWebcam = web.window.isSecureContext;

final hasLabelCamera = hasWebcam;

/// Whether the user has to turn it on first.
const labelCameraOnTrial = true;

/// Whether it can point out what looks like an item.
const canSpotLookAlikes = false;

/// The browser asks once the camera is opened.
Future<bool> askForCamera() async => true;

/// Whether it takes photos too.
const hasPhotoCamera = false;

Widget labelCameraView({
  required void Function(CameraCall) onCreated,
  required void Function(String event, Object? arguments) onEvent,
  bool photos = false,
}) => BrowserLabelCamera(onCreated: onCreated, onEvent: onEvent);

Webcam newWebcam() => BrowserWebcam();

/// The browser warns before they are lost instead.
UploadFiles? uploadFiles(Uri server) => null;

const hasSiteView = false;

const canReadWifi = false;

Stream<String?> wifiNames() => const Stream.empty();

Future<String?> askToReadWifi() async => null;

Future<({String? name, String? problem})> readWifi() async =>
    (name: null, problem: null);

// Shared with the existing site, so signing in to either does for both.
const _key = 'auth_token';

Future<String?> readToken(Uri server) async =>
    web.window.localStorage.getItem(_key);

Future<void> writeToken(Uri server, String? token) async {
  if (token == null) {
    web.window.localStorage.removeItem(_key);
    web.document.cookie =
        '$_key=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT';
  } else {
    web.window.localStorage.setItem(_key, token);
    web.document.cookie = '$_key=$token; path=/; SameSite=Strict';
  }
}

/// Downloads a PDF. Opening it in a tab, this long after the click, would be blocked as a pop-up.
Future<void> printPdf(Uint8List pdf, String name, {required Size size}) async {
  final url = web.URL.createObjectURL(
    web.Blob([pdf.toJS].toJS, web.BlobPropertyBag(type: 'application/pdf')),
  );
  (web.document.createElement('a') as web.HTMLAnchorElement)
    ..href = url
    ..download = name
    ..click();
  // Not at once: the browser reads it after the click returns.
  Future.delayed(
    const Duration(minutes: 1),
    () => web.URL.revokeObjectURL(url),
  );
}

final _ask = ((web.Event e) => e.preventDefault()).toJS;

final _unsaved = <Object>{};

/// Has the browser ask before leaving the page, while any [owner] wants it to.
void warnOnLeaving(Object owner, bool warn) {
  warn ? _unsaved.add(owner) : _unsaved.remove(owner);
  _unsaved.isNotEmpty
      ? web.window.addEventListener('beforeunload', _ask)
      : web.window.removeEventListener('beforeunload', _ask);
}

/// Leaves for the existing site's sign-in, which comes back here.
bool signInOnSite() {
  final here = web.window.location;
  web.window.sessionStorage.setItem(
    'return_to',
    '${here.pathname}${here.search}',
  );
  here.assign('/login');
  return true;
}

/// Opens the existing site, for what this app can't do yet.
Future<void> openSite(
  BuildContext context,
  Session session, {
  String path = '/',
  Query query = const {},
}) async => web.window.location.assign(
  '${session.server.replace(path: path, queryParameters: query.isEmpty ? null : query)}',
);

Future<void> signInHere(BuildContext context, Session session) async {}
