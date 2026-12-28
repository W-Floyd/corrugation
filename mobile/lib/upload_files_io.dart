import 'dart:io';
import 'dart:typed_data';

import 'upload_files.dart';

/// Files in a folder, which is made once needed.
class UploadFolder implements UploadFiles {
  UploadFolder(this._where);

  final Future<Directory> Function() _where;
  late final Future<Directory> _folder = _where().then(
    (d) => d.create(recursive: true),
  );

  static const _unfinished = '.part';

  Future<File> _file(String name) async =>
      File('${(await _folder).path}/$name');

  @override
  Future<List<String>> names() async => [
    await for (final f in (await _folder).list())
      if (f is File)
        if (f.uri.pathSegments.last case final name
            when !name.endsWith(_unfinished))
          name,
  ];

  @override
  Future<Uint8List> read(String name) async =>
      (await _file(name)).readAsBytes();

  @override
  Future<void> write(String name, Uint8List bytes) async {
    final file = await _file(name);
    // The same name each time, so that one left behind is written over.
    final part = File('${(await _folder).path}/$_unfinished');
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(file.path);
  }

  @override
  Future<void> delete(String name) async {
    try {
      await (await _file(name)).delete();
    } on PathNotFoundException {
      // As wanted.
    }
  }
}
