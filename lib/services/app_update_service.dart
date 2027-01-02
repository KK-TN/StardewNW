import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'android_storage_service.dart';
import 'app_log_service.dart';
import 'system_proxy_service.dart';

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

/// 全局应用内检查更新与下载安装服务（支持后台静默检测 + 三级红点状态广播）
/// 具备双通道容灾：优先 GitHub REST API；若公共代理节点触发 403 API 限流，
/// 自动无感降级到 `releases/latest` 网页 302 重定向解析，永不限流！
class AppUpdateService extends ChangeNotifier {
  static const String currentVersion = '1.14.2';
  static const String latestReleaseApi =
      'https://api.github.com/repos/KK-TN/StardewNW/releases/latest';
  static const String latestReleasePage =
      'https://github.com/KK-TN/StardewNW/releases/latest';

  final Dio _dio;
  AppReleaseInfo? _latestRelease;
  bool _checking = false;

  AppUpdateService(this._dio);

  AppReleaseInfo? get latestRelease => _latestRelease;
  bool get isChecking => _checking;

  /// 是否检测到可升级的新版本（用于驱动「我的 → 设置 → 检查更新」三级小红点）
  bool get hasAvailableUpdate => _latestRelease?.hasUpdate == true;

  /// 启动后后台静默检查一次更新（不阻塞 UI、不强弹窗、失败静默忽略）
  Future<void> checkInBackground() async {
    try {
      await checkForUpdate();
    } catch (_) {
      // 静默检查失败不打扰用户
    }
  }

  /// 向 GitHub Releases 检查是否存在新版本，并广播更新红点状态
  Future<AppReleaseInfo> checkForUpdate() async {
    _checking = true;
    notifyListeners();
    try {
      AppReleaseInfo info;
      try {
        info = await _checkViaGitHubApi();
      } catch (e) {
        AppLogService.instance.warn('Update', 'GitHub API 检查失败，尝试降级重定向检测：$e');
        info = await _checkViaWebRedirect();
      }
      _latestRelease = info;
      return info;
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  Future<AppReleaseInfo> _checkViaGitHubApi() async {
    final resp = await _dio.get(
      latestReleaseApi,
      options: Options(
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'StardewNW/$currentVersion',
        },
        receiveTimeout: const Duration(seconds: 12),
      ),
    );
    final data = resp.data;
    if (data is! Map<String, dynamic>) {
      throw Exception('检查更新返回格式异常');
    }

    final rawTag = (data['tag_name'] ?? '').toString().trim();
    final latest = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
    var notes = (data['body'] ?? '').toString().trim();
    if (_isGenericCompareOnlyNotes(notes) && latest.isNotEmpty) {
      final fetched = await _fetchReleaseNotesFromRepo('v$latest');
      if (fetched != null && fetched.isNotEmpty) {
        notes = fetched;
      }
    }
    if (notes.isEmpty) {
      notes = '- 包含新功能与体验优化。';
    }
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

  /// 零限流兜底：解析 https://github.com/KK-TN/StardewNW/releases/latest 的 302 跳转目标 tag
  Future<AppReleaseInfo> _checkViaWebRedirect() async {
    final resp = await _dio.get<String>(
      latestReleasePage,
      options: Options(
        followRedirects: false,
        validateStatus: (code) => code != null && code < 400,
        headers: {'User-Agent': 'StardewNW/$currentVersion'},
        receiveTimeout: const Duration(seconds: 12),
      ),
    );
    final loc = resp.headers.value('location') ?? resp.realUri.toString();
    final m = RegExp(r'/releases/tag/v?([0-9]+\.[0-9]+\.[0-9]+)')
        .firstMatch(loc);
    if (m == null) {
      throw Exception('无法解析最新版本标签，请稍后重试或检查网络代理。');
    }
    final latest = m.group(1)!;
    final tag = 'v$latest';
    final isAndroid = Platform.isAndroid;
    final isWindows = Platform.isWindows;
    final assetName = isAndroid
        ? 'StardewNW-Android.apk'
        : (isWindows ? 'StardewNW-Windows-x64.zip' : null);
    final downloadUrl = assetName != null
        ? 'https://github.com/KK-TN/StardewNW/releases/download/$tag/$assetName'
        : null;

    final notes = (await _fetchReleaseNotesFromRepo(tag)) ??
        '- 已检测到新版本 $tag，包含新功能与体验优化。';

    return AppReleaseInfo(
      latestVersion: latest,
      currentVersion: currentVersion,
      hasUpdate: _isVersionNewer(latest, currentVersion),
      releaseNotes: notes,
      htmlUrl: 'https://github.com/KK-TN/StardewNW/releases/tag/$tag',
      downloadUrl: downloadUrl,
      assetName: assetName,
    );
  }

  /// 判断 Release body 是否仅为 GitHub 自动生成的纯英文 Full Changelog 链接
  static bool _isGenericCompareOnlyNotes(String body) {
    final t = body.trim();
    if (t.isEmpty) return true;
    final nonEmptyLines =
        t.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (nonEmptyLines.length <= 2 &&
        nonEmptyLines.every((l) => l.contains('Full Changelog'))) {
      return true;
    }
    return false;
  }

  /// 从仓库 tag 对应的 `docs/release_notes.md` 拉取精简中文更新内容（302 降级时同样可见）
  Future<String?> _fetchReleaseNotesFromRepo(String tag) async {
    try {
      final resp = await _dio.get<String>(
        'https://raw.githubusercontent.com/KK-TN/StardewNW/$tag/docs/release_notes.md',
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 8),
        ),
      );
      final text = (resp.data ?? '').trim();
      return text.isNotEmpty ? text : null;
    } catch (_) {
      return null;
    }
  }

  /// 在软件内直接下载最新安装包（带进度回调）；Android 下载完自动拉起系统覆盖安装，Windows 自动原地更新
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

    final safeVer = release.latestVersion
        .replaceAll(RegExp(r'[^0-9A-Za-z._\-]'), '_');
    final fileName = Platform.isAndroid
        ? 'StardewNW-v$safeVer.apk'
        : (Platform.isWindows
            ? 'StardewNW-v$safeVer-Windows-x64.zip'
            : (release.assetName ?? 'StardewNW-v$safeVer.bin'));
    final savePath = p.join(updateDir.path, fileName);
    final oldFile = File(savePath);
    if (await oldFile.exists()) {
      try {
        await oldFile.delete();
      } catch (_) {}
    }

    // 下载前主动刷新一次 Windows 系统代理探测（防止用户刚开启加速器软件）
    if (Platform.isWindows) {
      SystemProxyService.detectWindowsSystemProxy(forceRefresh: true);
    }

    try {
      await _dio.download(
        url,
        savePath,
        options: Options(
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(minutes: 10),
          followRedirects: true,
        ),
        onReceiveProgress: (received, total) {
          if (total > 0) {
            onProgress((received / total).clamp(0.0, 1.0));
          }
        },
      );
    } on DioException catch (e) {
      final msg = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout =>
          '连接 GitHub 下载服务器超时，请确认加速器/代理已正常开启，或点击「前往发布页」用浏览器下载。',
        DioExceptionType.connectionError =>
          '无法连接 GitHub 下载服务器，请检查网络代理后重试，或点击「前往发布页」下载。',
        _ => '下载安装包失败（${e.message ?? e.type.name}），可重试或前往发布页下载。',
      };
      throw Exception(msg);
    }

    if (Platform.isAndroid) {
      await AndroidStorageService.installApk(savePath);
    } else if (Platform.isWindows) {
      final applied = await _tryWindowsInPlaceSelfUpdate(savePath);
      if (!applied) {
        await Process.start('explorer.exe', ['/select,', savePath]);
      }
    }
    return File(savePath);
  }

  /// 将 PowerShell 脚本文本编码为 UTF-16LE Base64（专供 powershell.exe -EncodedCommand，彻底免疫路径引号/中文/BOM）
  @visibleForTesting
  static String encodePowerShellUtf16Base64(String script) {
    final units = script.codeUnits;
    final bytes = <int>[];
    for (final u in units) {
      bytes.add(u & 0xFF);
      bytes.add((u >> 8) & 0xFF);
    }
    return base64Encode(bytes);
  }

  /// 构造安全稳健的 Windows 原地覆盖更新 PowerShell 脚本：
  /// 1. 全部路径单引号双写转义且全链路使用 -LiteralPath，彻底兼容单引号（zo'o）、方括号、中文与空格；
  /// 2. 精确等待旧进程 PID 退出释放 DLL 文件锁（超时强杀兜底），先解压至纯英文临时目录再逐项覆盖重试 5 次；
  /// 3. 全程记录诊断日志至 %TEMP%\stardewnw_last_update.log；覆盖完毕自动重启新版，异常则打开资源管理器选中 ZIP。
  @visibleForTesting
  static String buildWindowsUpdaterScript({
    required String zipPath,
    required String appDir,
    required String exePath,
    required int currentPid,
  }) {
    String psQuote(String raw) => "'${raw.replaceAll("'", "''")}'";
    final qZip = psQuote(zipPath);
    final qDir = psQuote(appDir);
    final qExe = psQuote(exePath);

    return '''
\$ErrorActionPreference = 'Stop'
\$zip = $qZip
\$dir = $qDir
\$exe = $qExe
\$oldPid = $currentPid
\$log = Join-Path \$env:TEMP 'stardewnw_last_update.log'

function Write-UpdLog([string]\$m) {
  Add-Content -LiteralPath \$log -Value ("[" + (Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "] " + \$m) -Encoding UTF8 -ErrorAction SilentlyContinue
}

Set-Content -LiteralPath \$log -Value ("[START] updaterPid=\$PID oldPid=\$oldPid dir=\$dir") -Encoding UTF8 -ErrorAction SilentlyContinue

try {
  Wait-Process -Id \$oldPid -Timeout 15 -ErrorAction SilentlyContinue
} catch {}
try {
  \$still = Get-Process -Id \$oldPid -ErrorAction SilentlyContinue
  if (\$still) {
    Stop-Process -Id \$oldPid -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
  }
} catch {}
Start-Sleep -Milliseconds 500

\$stage = Join-Path \$env:TEMP ("stardewnw_stage_" + [guid]::NewGuid().ToString("N"))
\$ok = \$false
for (\$attempt = 1; \$attempt -le 5; \$attempt++) {
  try {
    if (Test-Path -LiteralPath \$stage) {
      Remove-Item -LiteralPath \$stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    Expand-Archive -LiteralPath \$zip -DestinationPath \$stage -Force
    Get-ChildItem -LiteralPath \$stage -Force | ForEach-Object {
      Copy-Item -LiteralPath \$_.FullName -Destination \$dir -Recurse -Force
    }
    \$ok = \$true
    Write-UpdLog "Overwrite succeeded on attempt \$attempt"
    break
  } catch {
    Write-UpdLog ("Attempt \$attempt failed: " + \$_.Exception.Message)
    Start-Sleep -Seconds 1
  }
}
if (Test-Path -LiteralPath \$stage) {
  Remove-Item -LiteralPath \$stage -Recurse -Force -ErrorAction SilentlyContinue
}

if (\$ok) {
  Write-UpdLog "Relaunching \$exe"
  Start-Process -FilePath \$exe -WorkingDirectory \$dir
} else {
  Write-UpdLog "Fallback to explorer select zip"
  Start-Process explorer.exe -ArgumentList @('/select,', \$zip)
}
''';
  }

  /// Windows 端自动原地覆盖升级：
  /// 严禁使用 Dart `ProcessStartMode.detached` 直接启动 `powershell.exe`（Windows 下 DETACHED_PROCESS
  /// 会令 PowerShell 5.1 静默退出一行不跑）；改为通过 `Process.run` 调用原生 `Start-Process` 创建
  /// 彻底独立的隐藏后台 PowerShell 子进程，并以 UTF-16LE Base64 `-EncodedCommand` 传递更新脚本。
  Future<bool> _tryWindowsInPlaceSelfUpdate(String zipPath) async {
    try {
      final exePath = Platform.resolvedExecutable;
      final appDir = p.dirname(exePath);
      final exeName = p.basename(exePath);
      if (!exeName.toLowerCase().endsWith('.exe') ||
          exeName.toLowerCase() == 'flutter_tester.exe') {
        return false;
      }
      final probe = File(p.join(appDir, '.stardewnw_update_probe'));
      await probe.writeAsString('ok');
      await probe.delete();

      final psScript = buildWindowsUpdaterScript(
        zipPath: zipPath,
        appDir: appDir,
        exePath: exePath,
        currentPid: pid,
      );
      final encoded = encodePowerShellUtf16Base64(psScript);

      final launcherRes = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-WindowStyle',
          'Hidden',
          '-Command',
          "Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-EncodedCommand','$encoded')",
        ],
      );
      if (launcherRes.exitCode != 0) {
        AppLogService.instance.warn(
          'Update',
          'Windows 后台更新器拉起失败 (exit=${launcherRes.exitCode})：${launcherRes.stderr}',
        );
        return false;
      }
      Future.delayed(const Duration(milliseconds: 300), () => exit(0));
      return true;
    } catch (e) {
      AppLogService.instance.warn('Update', 'Windows 自动原地更新回退手动模式：$e');
      return false;
    }
  }

  /// 语义化版本号对比（如 1.8.0 > 1.7.0 返回 true）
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
