import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

class FileDownloadService {
  Future<String> download(String sourcePath, String fileName) async {
    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Source file not found', sourcePath);
    }

    if (Platform.isAndroid) {
      return await _saveAndroid(sourceFile, fileName) ??
          await _downloadViaShare(sourceFile, fileName);
    }

    if (Platform.isIOS) {
      return _downloadViaShare(sourceFile, fileName);
    }

    final destDir = await _getDesktopDownloadDirectory();
    return _copyFile(sourceFile, fileName, destDir);
  }

  /// Copies the file to the user's Downloads folder and returns the new
  /// path. Returns `null` where apps cannot write there (iOS, Android 10
  /// and older without the storage permission); never opens a share sheet.
  Future<String?> saveToDownloads(String sourcePath, String fileName) async {
    final sourceFile = File(sourcePath);
    if (Platform.isAndroid) return _saveAndroid(sourceFile, fileName);
    if (Platform.isIOS) return null;
    try {
      final dir = await getDownloadsDirectory();
      return dir == null ? null : await _copyFile(sourceFile, fileName, dir);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _saveAndroid(File sourceFile, String fileName) async {
    const downloadDirs = [
      '/storage/emulated/0/Download',
      '/storage/emulated/0/Downloads',
      '/sdcard/Download',
      '/sdcard/Downloads',
    ];

    for (final path in downloadDirs) {
      final dir = Directory(path);
      if (await dir.exists()) {
        try {
          return await _copyFile(sourceFile, fileName, dir);
        } catch (_) {
          // This candidate download directory exists but write failed
          // (e.g. permission denied). Fall through and try the next one.
          continue;
        }
      }
    }

    return null;
  }

  Future<Directory> _getDesktopDownloadDirectory() async {
    final dir = await getDownloadsDirectory();
    if (dir != null) return dir;

    try {
      final external = await getExternalStorageDirectory();
      if (external != null) return external;
    } catch (_) {
      // Not available on this platform (e.g. desktop) — fall back below.
    }

    return getApplicationDocumentsDirectory();
  }

  Future<String> _copyFile(
      File sourceFile, String fileName, Directory destDir) async {
    var finalPath = '${destDir.path}/$fileName';
    var copyIndex = 1;
    while (await File(finalPath).exists()) {
      final dot = fileName.lastIndexOf('.');
      final baseName = dot > 0 ? fileName.substring(0, dot) : fileName;
      final ext = dot > 0 ? fileName.substring(dot) : '';
      finalPath = '${destDir.path}/${baseName}_$copyIndex$ext';
      copyIndex++;
    }

    await sourceFile.copy(finalPath);
    return finalPath;
  }

  Future<String> _downloadViaShare(File sourceFile, String fileName) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(sourceFile.path)],
        text: fileName,
      ),
    );
    return sourceFile.path;
  }
}
