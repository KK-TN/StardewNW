import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'android_storage_service.dart';

/// 应用版本更新信息模型
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.hasUpdate,
    required this.releaseNotes,
    required this.htmlUrl,
    this.downloadUrl,
    this.assetName,
  });

  final String latestVersion;
  final String currentVersion;
  final bool hasUpdate;
  final String releaseNotes;
  final String htmlUrl;
  final String? downloadUrl;
  final String? assetName;
}

/// 应用内检查更新与下载安装服务（直连 GitHub Releases: KK-TN/StardewNW）
class AppUpdateService {
  static const String currentVersion = '1.5.0';
  static const String latestReleaseApi =
      'https://api.github.com/repos/KK-TN/StardewNW/releases/latest';

  final Dio _dio;

  AppUpdateService(this._dio);

  /// 向 GitHub Releases 检查是否存在新版本
  Future<AppReleaseInfo> checkForUpdate() async {
    final resp = await _dio.get(
      latestReleaseApi,
      options: Options(
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'StardewNW/$currentVersion',
        },
        receiveTimeout: const Duration(seconds: 15),
      ),
    );
    final data = resp.data;
    if (data is! Map<String, dynamic>) {
      throw Exception('检查更新返回格式异常');
    }

    final rawTag = (data['tag_name'] ?? '').toString().trim();
    final latest = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
    final notes = (data['body'] ?? '包含新功能与体验优化。').toString().trim();
    final htmlUrl = (data['html_url'] ??
            'https://github.com/KK-TN/StardewNW/releases')
        .toString();

    String? downloadUrl;
    String? assetName;
    final assets = data['assets'] as List<dynamic>? ?? const [];
    for (final item in assets) {
      if (item is! Map<String, dynamic>) continue;
      final name = (item['name'] ?? '').toString();
      final url = (item['browser_download_url'] ?? '').toString();
      if (Platform.isAndroid && name.toLowerCase().endsWith('.apk')) {
        downloadUrl = url;
        assetName = name;
        break;
      }
      if (Platform.isWindows &&
          name.toLowerCase().contains('windows') &&
          name.toLowerCase().endsWith('.zip')) {
        downloadUrl = url;
        assetName = name;
        break;
      }
    }

    return AppReleaseInfo(
      latestVersion: latest.isEmpty ? currentVersion : latest,
      currentVersion: currentVersion,
      hasUpdate: _isVersionNewer(latest, currentVersion),
      releaseNotes: notes,
      htmlUrl: htmlUrl,
      downloadUrl: downloadUrl,
      assetName: assetName,
    );
  }

  /// 在软件内直接下载最新安装包（带进度回调）；Android 下载完自动拉起系统覆盖安装
  Future<File> downloadAndApplyUpdate({
    required AppReleaseInfo release,
    required void Function(double progress) onProgress,
  }) async {
    final url = release.downloadUrl;
    if (url == null || url.isEmpty) {
      throw Exception('当前版本未找到适配本平台的安装包资源，请前往 Release 页面手动下载。');
    }

    Directory baseDir;
    if (Platform.isAndroid) {
      baseDir = (await getExternalStorageDirectory()) ??
          await getApplicationDocumentsDirectory();
    } else {
      baseDir = (await getDownloadsDirectory()) ??
          await getApplicationDocumentsDirectory();
    }
    final updateDir = Directory(p.join(baseDir.path, 'StardewNW_Updates'));
    if (!await updateDir.exists()) {
      await updateDir.create(recursive: true);
    }

    final fileName = release.assetName ??
        (Platform.isAndroid
            ? 'StardewNW-v${release.latestVersion}.apk'
            : 'StardewNW-v${release.latestVersion}-Windows-x64.zip');
    final savePath = p.join(updateDir.path, fileName);

    await _dio.download(
      url,
      savePath,
      options: Options(
        receiveTimeout: const Duration(minutes: 10),
        followRedirects: true,
      ),
      onReceiveProgress: (received, total) {
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      },
    );

    if (Platform.isAndroid) {
      await AndroidStorageService.installApk(savePath);
    } else if (Platform.isWindows) {
      // Windows 下载完成后自动打开资源管理器并选中新版绿色压缩包
      await Process.start('explorer.exe', ['/select,', savePath]);
    }
    return File(savePath);
  }

  /// 语义化版本号对比（如 1.5.0 > 1.4.1 返回 true）
  static bool isVersionNewer(String latest, String current) =>
      _isVersionNewer(latest, current);

  static bool _isVersionNewer(String latest, String current) {
    final a = latest
        .split('.')
        .map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final b = current
        .split('.')
        .map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final maxLen = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < maxLen; i++) {
      final va = i < a.length ? a[i] : 0;
      final vb = i < b.length ? b[i] : 0;
      if (va > vb) return true;
      if (va < vb) return false;
    }
    return false;
  }
}
