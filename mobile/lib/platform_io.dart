import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'label_camera.dart';
import 'place.dart';
import 'session.dart';
import 'site_page.dart';
import 'upload_files.dart';
import 'upload_files_io.dart';
import 'webcam.dart';

void initPlatform() {}

/// The server, where there is no choice of one.
Uri? get fixedServer => null;

final hasLabelCamera = Platform.isAndroid;

/// Whether the user has to turn it on first.
const labelCameraOnTrial = false;

/// Whether it can point out what looks like an item.
const canSpotLookAlikes = true;

Future<bool> askForCamera() async =>
    (await Permission.camera.request()).isGranted;

/// Whether it takes photos too.
final hasPhotoCamera = Platform.isAndroid;

Widget labelCameraView({
  required void Function(CameraCall) onCreated,
  required void Function(String event, Object? arguments) onEvent,
  bool photos = false,
}) => AndroidView(
  viewType: 'corrugation/label_camera',
  creationParams: {'photos': photos},
  creationParamsCodec: const StandardMessageCodec(),
  hitTestBehavior: PlatformViewHitTestBehavior.transparent,
  onPlatformViewCreated: (id) {
    final channel = MethodChannel('corrugation/label_camera/$id')
      ..setMethodCallHandler(
        (call) async => onEvent(call.method, call.arguments),
      );
    onCreated(channel.invokeMethod<Object?>);
  },
);

/// Whether a photo can be taken without an app of the system's own.
const hasWebcam = false;

Webcam newWebcam() => throw UnsupportedError('Only in a browser');

/// Whether the existing site can be shown, and signed in to, inside the app.
final hasSiteView = Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// Whether the app can tell which Wi-Fi it is on.
final canReadWifi = Platform.isAndroid;

/// The name of the Wi-Fi now and as it changes; null when on none, or not allowed to know.
Stream<String?> wifiNames() =>
    const EventChannel('corrugation/wifi').receiveBroadcastStream().cast();

/// Asks for what reading the Wi-Fi's name takes. Completes with what is missing, if anything.
Future<String?> askToReadWifi() async {
  if (!(await Permission.locationWhenInUse.request()).isGranted) {
    return 'Android only tells apps with location permission';
  }
  return null;
}

/// Completes with the name of the Wi-Fi, or why there is none.
Future<({String? name, String? problem})> readWifi() async {
  if (await askToReadWifi() case final problem?) {
    return (name: null, problem: problem);
  }
  if (!await Permission.locationWhenInUse.serviceStatus.isEnabled) {
    return (name: null, problem: 'Turn on location for Android to tell');
  }
  final name = await const EventChannel('corrugation/wifi/now')
      .receiveBroadcastStream()
      .cast<String?>()
      .first
      .timeout(const Duration(seconds: 3), onTimeout: () => null);
  return (
    name: name,
    problem: name == null
        ? 'Not on Wi-Fi, or allowed only approximate location'
        : null,
  );
}

// Kept per server, so a token can't reach a server it isn't from.
String _key(Uri server) => 'token:${server.origin}';

Future<String?> readToken(Uri server) =>
    SharedPreferencesAsync().getString(_key(server));

Future<void> writeToken(Uri server, String? token) => token == null
    ? SharedPreferencesAsync().remove(_key(server))
    : SharedPreferencesAsync().setString(_key(server), token);

/// Hands a PDF with pages of [size], in points, to the system's print dialog.
Future<void> printPdf(Uint8List pdf, String name, {required Size size}) =>
    Printing.layoutPdf(
      name: name,
      format: PdfPageFormat(size.width, size.height),
      dynamicLayout: false,
      onLayout: (_) => pdf,
    );

/// Kept per server too, as records' IDs mean nothing on another. Null if they can't be kept.
UploadFiles? uploadFiles(Uri server) => UploadFolder(
  () async => Directory(
    '${(await getApplicationSupportDirectory()).path}'
    '/uploads/${Uri.encodeComponent(server.origin)}',
  ),
);

/// Has the browser ask before leaving the page, while any [owner] wants it to.
void warnOnLeaving(Object owner, bool warn) {}

/// Leaves for the existing site's sign-in; false if there is none to leave for.
bool signInOnSite() => false;

/// Opens the existing site, for what this app can't do yet.
Future<void> openSite(
  BuildContext context,
  Session session, {
  String path = '/',
  Query query = const {},
}) async {
  final url = session.address.replace(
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
          // Sign-in providers only return to addresses they know.
          url: session.server.replace(path: '/login'),
          signingIn: true,
        ),
      ),
    );
