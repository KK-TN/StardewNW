import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

/// Shizuku 运行与授权状态
enum ShizukuStatus {
  /// 非 Android 平台
  unsupported,

  /// 手机未安装 Shizuku
  notInstalled,

  /// 已安装但未启动无线调试服务
  notRunning,

  /// 已启动，等待授予星露谷NW访问权限
  permissionNeeded,

  /// 已就绪，可直接穿透读写 Android/data/abc.smapi.gameloader/files/mods
  ready,
}

/// Android 原生 Shizuku、存储、SAF 与 WebView Cookie 通道
class AndroidStorageService {
  static const _channel = MethodChannel('com.stardewnw/storage');
  static const String smapiDefaultModsDir =
      '/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods';

  // ==================== Shizuku 免 Root 穿透 Android/data 通道 ====================

  /// 查询当前 Shizuku 状态
  static Future<ShizukuStatus> getShizukuStatus() async {
    if (!Platform.isAndroid) return ShizukuStatus.unsupported;
    try {
      final s = await _channel.invokeMethod<String>('getShizukuStatus');
      switch (s) {
        case 'not_installed':
          return ShizukuStatus.notInstalled;
        case 'not_running':
          return ShizukuStatus.notRunning;
        case 'permission_needed':
          return ShizukuStatus.permissionNeeded;
        case 'ready':
          return ShizukuStatus.ready;
        default:
          return ShizukuStatus.notRunning;
      }
    } catch (_) {
      return ShizukuStatus.notRunning;
    }
  }

  /// 弹出 Shizuku 官方权限授予窗口
  static Future<bool> requestShizukuPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      final res =
          await _channel.invokeMethod<bool>('requestShizukuPermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 一键拉起 Shizuku App（便于用户点击启动）
  static Future<bool> openShizukuApp() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('openShizukuApp');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 通过 Shizuku 扫描 SMAPI Mods 目录下的所有模组与 manifest.json
  static Future<List<Map<String, dynamic>>> shizukuListMods({
    String modsDir = smapiDefaultModsDir,
  }) async {
    final jsonStr = await _channel.invokeMethod<String>(
      'shizukuListMods',
      {'modsDir': modsDir},
    );
    if (jsonStr == null || jsonStr.isEmpty) return const [];
    final decoded = jsonDecode(jsonStr);
    if (decoded is! List) return const [];
    return decoded.whereType<Map<String, dynamic>>().toList();
  }

  /// 通过 Shizuku 一键启用 / 禁用模组
  static Future<bool> shizukuToggleMod(
    String modsDir,
    String folderName,
  ) async {
    final res = await _channel.invokeMethod<bool>(
      'shizukuToggleMod',
      {'modsDir': modsDir, 'folderName': folderName},
    );
    return res ?? false;
  }

  /// 通过 Shizuku 删除单个模组
  static Future<bool> shizukuDeleteMod(
    String modsDir,
    String folderName,
  ) async {
    final res = await _channel.invokeMethod<bool>(
      'shizukuDeleteMod',
      {'modsDir': modsDir, 'folderName': folderName},
    );
    return res ?? false;
  }

  /// 通过 Shizuku 一键清空全部模组
  static Future<int> shizukuClearMods(String modsDir) async {
    final res = await _channel.invokeMethod<int>(
      'shizukuClearMods',
      {'modsDir': modsDir},
    );
    return res ?? 0;
  }

  /// 通过 Shizuku 直接把 .zip 压缩包静默解压写入 SMAPI 手机版 mods 目录
  static Future<int> shizukuExtractZip({
    required String zipPath,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<int>(
      'shizukuExtractZip',
      {'modsDir': modsDir, 'zipPath': zipPath},
    );
    return res ?? 0;
  }

  /// 通过 Shizuku 在 SMAPI Mods 目录中反查所有包含指定同名资源文件的已装 MOD
  static Future<List<Map<String, dynamic>>> shizukuFindPatchMatches({
    required List<String> fileNames,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final jsonStr = await _channel.invokeMethod<String>(
      'shizukuFindPatchMatches',
      {
        'modsDir': modsDir,
        'fileNamesJson': jsonEncode(fileNames),
      },
    );
    if (jsonStr == null || jsonStr.isEmpty) return const [];
    final decoded = jsonDecode(jsonStr);
    if (decoded is! List) return const [];
    return decoded.whereType<Map<String, dynamic>>().toList();
  }

  /// 通过 Shizuku 将补丁 .zip 内的资源文件精准覆盖替换到指定已装 MOD 内部对应子路径
  static Future<int> shizukuApplyPatchZip({
    required String zipPath,
    required String targetModFolder,
    required List<Map<String, dynamic>> mappings,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<int>(
      'shizukuApplyPatchZip',
      {
        'modsDir': modsDir,
        'zipPath': zipPath,
        'targetModFolder': targetModFolder,
        'mappingsJson': jsonEncode(mappings),
      },
    );
    return res ?? 0;
  }

  /// 在 Android App 主进程用 7-Zip-JBinding 原生引擎解压 .rar(含 RAR5) / .7z / .zip 到暂存目录
  static Future<int> extractArchiveToDir({
    required String archivePath,
    required String outputDir,
  }) async {
    final res = await _channel.invokeMethod<int>(
      'extractArchiveToDir',
      {
        'archivePath': archivePath,
        'outputDir': outputDir,
      },
    );
    return res ?? 0;
  }

  /// 通过 Shizuku 将已解包好的暂存目录安装进 SMAPI 手机版 Mods 目录（自动识别 manifest.json 并赋权）
  static Future<int> shizukuInstallFromStagingDir({
    required String stagingDir,
    required String fallbackFolderName,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<int>(
      'shizukuInstallFromStagingDir',
      {
        'modsDir': modsDir,
        'stagingDir': stagingDir,
        'fallbackFolderName': fallbackFolderName,
      },
    );
    return res ?? 0;
  }

  /// 通过 Shizuku 将已解包暂存目录中的补丁文件精准覆盖替换到目标已装 MOD 对应路径
  static Future<int> shizukuApplyPatchFromStagingDir({
    required String stagingDir,
    required String targetModFolder,
    required List<Map<String, dynamic>> mappings,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<int>(
      'shizukuApplyPatchFromStagingDir',
      {
        'modsDir': modsDir,
        'stagingDir': stagingDir,
        'targetModFolder': targetModFolder,
        'mappingsJson': jsonEncode(mappings),
      },
    );
    return res ?? 0;
  }

  /// 通过 Shizuku 读取指定 MOD 目录下的文本文件（如 manifest.json 或 i18n/default.json）
  static Future<String> shizukuReadModTextFile({
    required String folderName,
    required String relPath,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<String>(
      'shizukuReadModTextFile',
      {
        'modsDir': modsDir,
        'folderName': folderName,
        'relPath': relPath,
      },
    );
    return res ?? '';
  }

  /// 通过 Shizuku 写入指定 MOD 目录下的文本文件（支持首次自动原版备份 + 777 赋权）
  static Future<bool> shizukuWriteModTextFile({
    required String folderName,
    required String relPath,
    required String content,
    bool backupIfAbsent = false,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<bool>(
      'shizukuWriteModTextFile',
      {
        'modsDir': modsDir,
        'folderName': folderName,
        'relPath': relPath,
        'content': content,
        'backupIfAbsent': backupIfAbsent,
      },
    );
    return res ?? false;
  }

  /// 通过 Shizuku 还原原版备份文件（如 manifest.json）或删除机翻生成文件（如 i18n/zh.json）
  static Future<bool> shizukuRestoreOrDeleteModFile({
    required String folderName,
    required String relPath,
    required bool restoreFromBackup,
    String modsDir = smapiDefaultModsDir,
  }) async {
    final res = await _channel.invokeMethod<bool>(
      'shizukuRestoreOrDeleteModFile',
      {
        'modsDir': modsDir,
        'folderName': folderName,
        'relPath': relPath,
        'restoreFromBackup': restoreFromBackup,
      },
    );
    return res ?? false;
  }

  /// 通过 Shizuku 读取手机端 SMAPI 最新运行/崩溃日志（SMAPI-latest.txt / SMAPI-crash.txt）
  static Future<Map<String, dynamic>> shizukuReadSmapiErrorLog({
    String modsDir = smapiDefaultModsDir,
  }) async {
    final jsonStr = await _channel.invokeMethod<String>(
      'shizukuReadSmapiErrorLog',
      {'modsDir': modsDir},
    );
    if (jsonStr == null || jsonStr.isEmpty) return const {'found': false};
    final decoded = jsonDecode(jsonStr);
    if (decoded is Map<String, dynamic>) return decoded;
    return const {'found': false};
  }

  // ==================== 基础存储 & Cookie & SAF 通道 ====================

  static Future<bool> hasAllFilesAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('hasAllFilesAccess');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestAllFilesAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('requestAllFilesAccess');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String> getNexusCookies() async {
    if (!Platform.isAndroid) return '';
    try {
      final res = await _channel.invokeMethod<String>('getNexusCookies');
      return res ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 通过 FileProvider 拉起系统安装器覆盖安装新版 APK
  static Future<bool> installApk(String apkPath) async {
    if (!Platform.isAndroid) return false;
    final res = await _channel.invokeMethod<bool>(
      'installApk',
      {'apkPath': apkPath},
    );
    return res ?? false;
  }

  static Future<String?> requestSmapiSafAccess({
    String subPath = 'Android/data/abc.smapi.gameloader/files/mods',
  }) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>(
        'requestSmapiSafAccess',
        {'subPath': subPath},
      );
    } catch (_) {
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> listSafMods(String treeUri) async {
    final res = await _channel.invokeMethod<List<dynamic>>(
      'listSafMods',
      {'treeUri': treeUri},
    );
    if (res == null) return const [];
    return res
        .whereType<Map<dynamic, dynamic>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  static Future<bool> toggleSafMod(String treeUri, String folderName) async {
    final res = await _channel.invokeMethod<bool>(
      'toggleSafMod',
      {'treeUri': treeUri, 'folderName': folderName},
    );
    return res ?? false;
  }

  static Future<bool> deleteSafMod(String treeUri, String folderName) async {
    final res = await _channel.invokeMethod<bool>(
      'deleteSafMod',
      {'treeUri': treeUri, 'folderName': folderName},
    );
    return res ?? false;
  }

  static Future<int> clearSafMods(String treeUri) async {
    final res = await _channel.invokeMethod<int>(
      'clearSafMods',
      {'treeUri': treeUri},
    );
    return res ?? 0;
  }

  static Future<int> extractZipToSafMods(String treeUri, String zipPath) async {
    final res = await _channel.invokeMethod<int>(
      'extractZipToSafMods',
      {'treeUri': treeUri, 'zipPath': zipPath},
    );
    return res ?? 0;
  }

  /// 将已下载的 MOD 压缩包导出至手机公共 Download/StardewNW 目录（Android 10+ 走 MediaStore 零权限要求）
  static Future<String> exportFileToDownloads({
    required String sourcePath,
    required String displayName,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('仅 Android 平台支持 MediaStore.Downloads 导出');
    }
    final res = await _channel.invokeMethod<String>(
      'exportFileToDownloads',
      {
        'sourcePath': sourcePath,
        'displayName': displayName,
      },
    );
    if (res == null || res.trim().isEmpty) {
      throw Exception('导出文件未返回保存路径');
    }
    return res;
  }
}
