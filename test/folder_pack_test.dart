import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_share/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('runPackFolderToZip packs an empty folder without isolate errors', () async {
    final temp = await Directory.systemTemp.createTemp('fs_empty_folder_test_');
    try {
      final emptyDir = Directory('${temp.path}${Platform.pathSeparator}XYZ');
      await emptyDir.create();
      final zipPath = '${temp.path}${Platform.pathSeparator}XYZ.zip';

      await runPackFolderToZip(emptyDir.path, zipPath, 'XYZ');

      final zipFile = File(zipPath);
      expect(await zipFile.exists(), isTrue);
      expect(await zipFile.length(), greaterThan(0));

      final bytes = await zipFile.readAsBytes();
      final decoded = ZipDecoder().decodeBytes(bytes);
      expect(decoded.files.any((f) => f.name == 'XYZ/'), isTrue);
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test('runPackFolderToZip packs nested folders and files', () async {
    final temp = await Directory.systemTemp.createTemp('fs_nested_folder_test_');
    try {
      final rootDir = Directory('${temp.path}${Platform.pathSeparator}Root');
      final subDir = Directory('${rootDir.path}${Platform.pathSeparator}Sub');
      await subDir.create(recursive: true);
      final file = File('${subDir.path}${Platform.pathSeparator}hello.txt');
      await file.writeAsString('world');
      final zipPath = '${temp.path}${Platform.pathSeparator}Root.zip';

      await runPackFolderToZip(rootDir.path, zipPath, 'Root');

      final zipFile = File(zipPath);
      expect(await zipFile.exists(), isTrue);
      expect(await zipFile.length(), greaterThan(0));

      final bytes = await zipFile.readAsBytes();
      final decoded = ZipDecoder().decodeBytes(bytes);
      expect(decoded.files.any((f) => f.name == 'Root/Sub/hello.txt'), isTrue);
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
