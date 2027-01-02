import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../models/mod_models.dart';
import 'android_storage_service.dart';

/// 单文件导出结果
class ModSingleExportResult {
  const ModSingleExportResult({
    required this.exported,
    this.cancelled = false,
    this.savedLocation = '',
    this.targetDirectory = '',
    this.errorMessage,
  });

  final bool exported;
  final bool cancelled;

  /// 面向用户的可读保存位置（如 Download/StardewNW/xxx.zip 或完整本地文件路径）
  final String savedLocation;

  /// 目标所在文件夹路径（供 Windows 快捷打开文件夹）
  final String targetDirectory;
  final String? errorMessage;
}

/// 批量导出汇总结果
class ModBatchExportResult {
  const ModBatchExportResult({
    required this.successCount,
    required this.failedCount,
    this.cancelled = false,
    this.targetLocation = '',
    this.targetDirectory = '',
    this.firstError,
  });

  final int successCount;
  final int failedCount;
  final bool cancelled;
  final String targetLocation;
  final String targetDirectory;
  final String? firstError;
}

/// 已下载 MOD 压缩包导出到本地服务（双端支持 + 文件头魔数自动识别真实扩展名）
class ModExportService {
  static const Set<String> _knownArchiveExts = {
    '.zip',
    '.rar',
    '.7z',
    '.tar',
    '.gz',
    '.tgz',
    '.xz',
  };

  /// 根据文件头魔数字节精准识别压缩包真实扩展名（解决 N 网新版 CDN 无后缀 UUID 缓存文件问题）
  @visibleForTesting
  static String detectArchiveExtension(
    List<int> headerBytes, {
    String fallbackName = '',
  }) {
    // ZIP: 50 4B 03 04 / 50 4B 05 06 / 50 4B 07 08
    if (headerBytes.length >= 4 &&
        headerBytes[0] == 0x50 &&
        headerBytes[1] == 0x4B &&
        ((headerBytes[2] == 0x03 && headerBytes[3] == 0x04) ||
            (headerBytes[2] == 0x05 && headerBytes[3] == 0x06) ||
            (headerBytes[2] == 0x07 && headerBytes[3] == 0x08))) {
      return '.zip';
    }
    // RAR4 / RAR5: 52 61 72 21 1A 07 ("Rar!\x1a\x07")
    if (headerBytes.length >= 6 &&
        headerBytes[0] == 0x52 &&
        headerBytes[1] == 0x61 &&
        headerBytes[2] == 0x72 &&
        headerBytes[3] == 0x21 &&
        headerBytes[4] == 0x1A &&
        headerBytes[5] == 0x07) {
      return '.rar';
    }
    // 7z: 37 7A BC AF 27 1C
    if (headerBytes.length >= 6 &&
        headerBytes[0] == 0x37 &&
        headerBytes[1] == 0x7A &&
        headerBytes[2] == 0xBC &&
        headerBytes[3] == 0xAF &&
        headerBytes[4] == 0x27 &&
        headerBytes[5] == 0x1C) {
      return '.7z';
    }
    // GZIP: 1F 8B
    if (headerBytes.length >= 2 &&
        headerBytes[0] == 0x1F &&
        headerBytes[1] == 0x8B) {
      return '.gz';
    }

    final ext = p.extension(fallbackName.trim()).toLowerCase();
    if (_knownArchiveExts.contains(ext)) {
      return ext;
    }
    return '.zip';
  }

  /// 读取源文件前 8 字节识别真实压缩包扩展名
  static Future<String> detectArchiveExtensionFromFile(
    String filePath, {
    String fallbackName = '',
  }) async {
    try {
      final raf = await File(filePath).open(mode: FileMode.read);
      try {
        final bytes = await raf.read(8);
        return detectArchiveExtension(
          bytes,
          fallbackName: fallbackName.isNotEmpty ? fallbackName : filePath,
        );
      } finally {
        await raf.close();
      }
    } catch (_) {
      return detectArchiveExtension(
        const [],
        fallbackName: fallbackName.isNotEmpty ? fallbackName : filePath,
      );
    }
  }

  /// 清理跨平台非法文件名字符并压缩连续空白
  static String _sanitizeSegment(String input) {
    return input
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'^[\.\s]+|[\.\s]+$'), '');
  }

  /// 剥离文件名末尾已知压缩包扩展名
  static String _stripArchiveExt(String input) {
    final trimmed = input.trim();
    final ext = p.extension(trimmed).toLowerCase();
    if (_knownArchiveExts.contains(ext) && trimmed.length > ext.length) {
      return trimmed.substring(0, trimmed.length - ext.length).trim();
    }
    return trimmed;
  }

  /// 构建干净、可读、跨平台合法的导出文件名（自动识别扩展名，避免重名或无后缀乱码）
  @visibleForTesting
  static String buildExportFileName({
    required String modName,
    required String fileName,
    required int modId,
    required String extension,
  }) {
    final normExt = extension.startsWith('.')
        ? extension.toLowerCase()
        : '.${extension.toLowerCase()}';
    final safeMod = _sanitizeSegment(_stripArchiveExt(modName));
    final safeFile = _sanitizeSegment(_stripArchiveExt(fileName));

    String stem;
    if (safeMod.isEmpty && safeFile.isEmpty) {
      stem = modId > 0 ? 'StardewMod_$modId' : 'StardewMod';
    } else if (safeMod.isEmpty) {
      stem = safeFile;
    } else if (safeFile.isEmpty ||
        safeFile.toLowerCase() == safeMod.toLowerCase() ||
        safeFile.toLowerCase().contains(safeMod.toLowerCase())) {
      stem = safeFile.isNotEmpty ? safeFile : safeMod;
    } else if (safeMod.toLowerCase().contains(safeFile.toLowerCase())) {
      stem = safeMod;
    } else {
      stem = '$safeMod - $safeFile';
    }

    // 限制主体长度避免 Windows / Android 路径过长
    if (stem.length > 84) {
      stem = stem.substring(0, 84).trim();
    }
    final idTag = modId > 0 && !stem.contains('#$modId') ? ' (#$modId)' : '';
    return '$stem$idTag$normExt';
  }

  /// 在桌面端目标文件夹中自动生成不覆盖已有文件的目标路径（如 `foo (1).zip`）
  @visibleForTesting
  static String resolveUniqueFilePath(String directoryPath, String fileName) {
    final ext = p.extension(fileName);
    final base = ext.isNotEmpty
        ? fileName.substring(0, fileName.length - ext.length)
        : fileName;
    var candidate = p.join(directoryPath, fileName);
    int index = 1;
    while (File(candidate).existsSync()) {
      candidate = p.join(directoryPath, '$base ($index)$ext');
      index++;
    }
    return candidate;
  }

  /// 导出单个已下载完成的 MOD 压缩包到本地
  static Future<ModSingleExportResult> exportSingleMod(
    DownloadedModRecord record,
  ) async {
    final srcPath = record.localPath.trim();
    if (srcPath.isEmpty || !File(srcPath).existsSync()) {
      return const ModSingleExportResult(
        exported: false,
        errorMessage: '本地缓存压缩包不存在，请先从原 MOD 重新下载。',
      );
    }

    try {
      final ext = await detectArchiveExtensionFromFile(
        srcPath,
        fallbackName: record.fileName.isNotEmpty ? record.fileName : srcPath,
      );
      final suggestedName = buildExportFileName(
        modName: record.modName,
        fileName: record.fileName,
        modId: record.modId,
        extension: ext,
      );

      if (Platform.isAndroid) {
        final saved = await AndroidStorageService.exportFileToDownloads(
          sourcePath: srcPath,
          displayName: suggestedName,
        );
        return ModSingleExportResult(
          exported: true,
          savedLocation: saved,
        );
      }

      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: '导出 MOD 压缩包到本地',
        fileName: suggestedName,
      );
      if (savePath == null || savePath.trim().isEmpty) {
        return const ModSingleExportResult(exported: false, cancelled: true);
      }

      var finalPath = savePath.trim();
      if (p.extension(finalPath).isEmpty) {
        finalPath = '$finalPath$ext';
      }
      await _copyFileStream(srcPath, finalPath);
      return ModSingleExportResult(
        exported: true,
        savedLocation: finalPath,
        targetDirectory: p.dirname(finalPath),
      );
    } catch (e) {
      return ModSingleExportResult(
        exported: false,
        errorMessage: '$e',
      );
    }
  }

  /// 批量将所有本机存在的已下载 MOD 压缩包一键导出到本地
  static Future<ModBatchExportResult> exportAllMods(
    List<DownloadedModRecord> records, {
    void Function(int done, int total, String currentName)? onProgress,
  }) async {
    final validRecords = records
        .where((r) => r.localPath.trim().isNotEmpty && File(r.localPath).existsSync())
        .toList();
    if (validRecords.isEmpty) {
      return const ModBatchExportResult(
        successCount: 0,
        failedCount: 0,
        firstError: '当前没有可导出的本地 MOD 压缩包文件。',
      );
    }

    String targetDir = '';
    if (!Platform.isAndroid) {
      final picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择 MOD 批量导出目标文件夹',
      );
      if (picked == null || picked.trim().isEmpty) {
        return const ModBatchExportResult(
          successCount: 0,
          failedCount: 0,
          cancelled: true,
        );
      }
      targetDir = picked.trim();
    }

    int success = 0;
    int failed = 0;
    String? firstError;

    for (int i = 0; i < validRecords.length; i++) {
      final rec = validRecords[i];
      onProgress?.call(i, validRecords.length, rec.modName);
      try {
        final ext = await detectArchiveExtensionFromFile(
          rec.localPath,
          fallbackName: rec.fileName.isNotEmpty ? rec.fileName : rec.localPath,
        );
        final exportName = buildExportFileName(
          modName: rec.modName,
          fileName: rec.fileName,
          modId: rec.modId,
          extension: ext,
        );
        if (Platform.isAndroid) {
          await AndroidStorageService.exportFileToDownloads(
            sourcePath: rec.localPath,
            displayName: exportName,
          );
        } else {
          final destPath = resolveUniqueFilePath(targetDir, exportName);
          await _copyFileStream(rec.localPath, destPath);
        }
        success++;
      } catch (e) {
        failed++;
        firstError ??= '${rec.modName}：$e';
      }
    }
    onProgress?.call(validRecords.length, validRecords.length, '');

    return ModBatchExportResult(
      successCount: success,
      failedCount: failed,
      targetLocation: Platform.isAndroid ? '手机存储/Download/StardewNW' : targetDir,
      targetDirectory: targetDir,
      firstError: firstError,
    );
  }

  /// 桌面端打开指定导出文件夹（方便用户立刻查看导出的压缩包）
  static Future<void> openDirectoryInSystemExplorer(String dirPath) async {
    if (dirPath.trim().isEmpty || !Directory(dirPath).existsSync()) return;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [dirPath]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [dirPath]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [dirPath]);
      }
    } catch (_) {}
  }

  static Future<void> _copyFileStream(String srcPath, String dstPath) async {
    final dstFile = File(dstPath);
    await dstFile.parent.create(recursive: true);
    final sink = dstFile.openWrite();
    try {
      await sink.addStream(File(srcPath).openRead());
      await sink.flush();
    } finally {
      await sink.close();
    }
  }
}
