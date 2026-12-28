import 'dart:typed_data';

/// Where uploads are kept until sent, so that they outlast the app being closed.
abstract interface class UploadFiles {
  Future<List<String>> names();
  Future<Uint8List> read(String name);

  /// All of it or, if cut short, nothing.
  Future<void> write(String name, Uint8List bytes);

  /// Fine if there is no such file.
  Future<void> delete(String name);
}
