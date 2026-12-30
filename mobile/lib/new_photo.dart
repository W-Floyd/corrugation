import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'api.dart';
import 'platform.dart';
import 'webcam.dart';

/// A photo not on any record yet.
class NewPhoto {
  NewPhoto(this.bytes, this.name, {this.type, this._uploaded});

  final Uint8List bytes;
  final String name;
  final String? type;

  int? _uploaded;

  /// Its ID on the server, once there.
  int? get uploaded => _uploaded;

  /// Uploads it, only once however often a failed save is retried.
  Future<int> upload(Api api) async =>
      _uploaded ??= await api.uploadPhoto(bytes, name, type: type);
}

/// Elsewhere there is no camera app, or only a file chooser in its place.
bool get _hasCameraApp =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

bool get canTakePhoto => _hasCameraApp || hasWebcam;

/// Null if none was taken.
Future<NewPhoto?> takePhoto(BuildContext context) async {
  if (!_hasCameraApp) {
    return Navigator.push<NewPhoto>(
      context,
      MaterialPageRoute(builder: (_) => WebcamPage(webcam: newWebcam())),
    );
  }
  final file = await ImagePicker().pickImage(source: ImageSource.camera);
  return file == null ? null : _read(file);
}

Future<List<NewPhoto>> choosePhotos() async => Future.wait([
  for (final f in await ImagePicker().pickMultiImage()) _read(f),
]);

Future<NewPhoto?> choosePhoto() async {
  final file = await ImagePicker().pickImage(source: ImageSource.gallery);
  return file == null ? null : _read(file);
}

/// Asks which, where there is a camera. Null if none was got.
Future<NewPhoto?> takeOrChoosePhoto(BuildContext context) async {
  if (!canTakePhoto) return choosePhoto();
  final take = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Take photo'),
            onTap: () => Navigator.pop(context, true),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose photo'),
            onTap: () => Navigator.pop(context, false),
          ),
        ],
      ),
    ),
  );
  if (take == null || !context.mounted) return null;
  return take ? takePhoto(context) : choosePhoto();
}

/// Photos taken just before Android, short of memory, closed this app behind the camera.
Future<List<NewPhoto>> lostPhotos() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return [];
  final lost = await ImagePicker().retrieveLostData();
  return Future.wait([for (final f in lost.files ?? <XFile>[]) _read(f)]);
}

Future<List<NewPhoto>> readPhotos(Iterable<XFile> files) =>
    Future.wait(files.map(_read));

/// Whether a file is a photo the server could take. Not every system gives its [type].
bool isPhoto(String name, String? type) => (type ?? '').isEmpty
    ? const {
        'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', //
      }.contains(name.split('.').last.toLowerCase())
    : type!.startsWith('image/') && !type.startsWith('image/svg');

Future<NewPhoto> _read(XFile file) async =>
    NewPhoto(await file.readAsBytes(), file.name, type: file.mimeType);

/// A PNG no larger than a search by photo needs, the right way up, and in a format the server
/// reads whatever the original was.
Future<Uint8List> shrinkForSearch(Uint8List photo) async {
  const side = 512;
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(photo),
    getTargetSize: (width, height) {
      final short = width < height ? width : height;
      if (short <= side) return const ui.TargetImageSize();
      return ui.TargetImageSize(
        width: (width * side / short).round(),
        height: (height * side / short).round(),
      );
    },
  );
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
