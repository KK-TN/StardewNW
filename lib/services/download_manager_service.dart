import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../models/mod_models.dart';
import 'mod_export_service.dart';
import 'mod_installer_service.dart';
import 'nexus_api_service.dart';
import 'settings_service.dart';

/// 全局统一后台下载管理器（支持携带 WebView Cookie/Referer 接管下载 + 失败一键原地重试）
class DownloadManagerService extends ChangeNotifier {
  final NexusApiService api;
  final ModInstallerService installer;
  final SettingsService settings;

  final List<ActiveDownloadTask> _activeTasks = [];
  final Map<String, CancelToken> _cancelTokens = {};

  DownloadManagerService({
    required this.api,
    required this.installer,
    required this.settings,
  });

  List<ActiveDownloadTask> get activeTasks => List.unmodifiable(_activeTasks);

  int get downloadingCount => _activeTasks
      .where((t) => t.status == DownloadTaskStatus.downloading)
      .length;

  ActiveDownloadTask? findActiveTask(int modId, int fileId) {
    for (final t in _activeTasks) {
      if (t.modId == modId &&
          t.fileId == fileId &&
          t.status == DownloadTaskStatus.downloading) {
        return t;
      }
    }
    return null;
  }

  /// 会员模式：通过 API 获取直链并加入后台下载队列
  Future<void> enqueuePremiumDownload({
    required NexusMod mod,
    required ModFile file,
    String? displayModName,
  }) async {
    final downloadUrl = await api.fetchPremiumDownloadUrl(
      modId: mod.modId,
      fileId: file.fileId,
    );
    await enqueueDirectUrlDownload(
      mod: mod,
      file: file,
      downloadUrl: downloadUrl,
      displayModName: displayModName,
      isPremiumTask: true,
    );
  }

  /// 通用直链下载入口（自动携带 Cookie / User-Agent / Referer，防止 CDN 403 中断）
  Future<void> enqueueDirectUrlDownload({
    required NexusMod mod,
    required ModFile file,
    required String downloadUrl,
    String? displayModName,
    String? cookieHeader,
    String? userAgent,
    bool isPremiumTask = false,
  }) async {
    final rawFileName = file.uri.isNotEmpty
        ? file.uri
        : '${mod.name}_${file.version}_${file.fileId}.zip';
    final safeName = rawFileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');

    final taskId =
        '${mod.modId}_${file.fileId}_${DateTime.now().millisecondsSinceEpoch}';
    final task = ActiveDownloadTask(
      taskId: taskId,
      modId: mod.modId,
      modName: displayModName ?? mod.name,
      fileId: file.fileId,
      fileName: file.name,
      saveFileName: safeName,
      downloadUrl: downloadUrl,
      cookieHeader: cookieHeader,
      userAgent: userAgent,
      isPremiumTask: isPremiumTask,
    );

    _activeTasks.insert(0, task);
    notifyListeners();
    await _runTaskDownload(task);
  }

  /// 失败任务一键原地重试（无需回到详情页重开网页）
  Future<void> retryTask(String taskId) async {
    final idx = _activeTasks.indexWhere((t) => t.taskId == taskId);
    if (idx == -1) return;
    final task = _activeTasks[idx];

    task.status = DownloadTaskStatus.downloading;
    task.errorMessage = null;
    task.progress = 0;
    task.receivedBytes = 0;
    notifyListeners();

    // 若是会员任务，重新刷新一次直链以防过期
    if (task.isPremiumTask) {
      try {
        task.downloadUrl = await api.fetchPremiumDownloadUrl(
          modId: task.modId,
          fileId: task.fileId,
        );
      } catch (e) {
        task.status = DownloadTaskStatus.failed;
        task.errorMessage = e.toString();
        notifyListeners();
        return;
      }
    }
    await _runTaskDownload(task);
  }

  Future<void> _runTaskDownload(ActiveDownloadTask task) async {
    final url = task.downloadUrl;
    if (url == null || url.isEmpty) {
      task.status = DownloadTaskStatus.failed;
      task.errorMessage = '下载链接已失效，请重新点击下载';
      notifyListeners();
      return;
    }

    final cancelToken = CancelToken();
    _cancelTokens[task.taskId] = cancelToken;

    try {
      final dir = await installer.getDownloadDirectory();
      final savePath = p.join(dir.path, task.saveFileName);

      final headers = <String, dynamic>{
        'User-Agent': (task.userAgent != null && task.userAgent!.isNotEmpty)
            ? task.userAgent
            : 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
        'Referer': 'https://www.nexusmods.com/stardewvalley/mods/${task.modId}',
        'Accept': '*/*',
      };
      if (task.cookieHeader != null && task.cookieHeader!.isNotEmpty) {
        headers['Cookie'] = task.cookieHeader;
      }

      await api.dio.download(
        url,
        savePath,
        cancelToken: cancelToken,
        options: Options(
          headers: headers,
          followRedirects: true,
          receiveTimeout: const Duration(minutes: 10),
        ),
        onReceiveProgress: (received, total) {
          task.receivedBytes = received;
          task.totalBytes = total;
          if (total > 0) {
            task.progress = (received / total).clamp(0.0, 1.0);
          }
          notifyListeners();
        },
      );

      // 兼容新版 N 网 CDN 无扩展名 UUID 文件：下载完立即按文件头魔数补全真实扩展名（.zip/.rar/.7z）
      String finalSavePath = savePath;
      if (p.extension(finalSavePath).isEmpty && await File(finalSavePath).exists()) {
        try {
          final detectedExt =
              await ModExportService.detectArchiveExtensionFromFile(
            finalSavePath,
            fallbackName: task.fileName,
          );
          final renamedPath = '$finalSavePath$detectedExt';
          await File(finalSavePath).rename(renamedPath);
          finalSavePath = renamedPath;
        } catch (_) {}
      }

      _activeTasks.removeWhere((t) => t.taskId == task.taskId);
      _cancelTokens.remove(task.taskId);
      await settings.addDownloadRecord(
        DownloadedModRecord(
          modId: task.modId,
          fileId: task.fileId,
          modName: task.modName,
          fileName: task.fileName,
          localPath: finalSavePath,
          downloadedAt: DateTime.now(),
          installed: false,
        ),
      );
      notifyListeners();
    } on DioException catch (e) {
      _cancelTokens.remove(task.taskId);
      if (CancelToken.isCancel(e)) {
        _activeTasks.removeWhere((t) => t.taskId == task.taskId);
      } else {
        task.status = DownloadTaskStatus.failed;
        final code = e.response?.statusCode;
        task.errorMessage = code == 403 || code == 410
            ? '下载链接已过期或被校验拦截（$code），请点击重试或重新下载'
            : '下载中断（${code ?? e.type.name}），可点击右侧重试';
      }
      notifyListeners();
    } catch (e) {
      _cancelTokens.remove(task.taskId);
      task.status = DownloadTaskStatus.failed;
      task.errorMessage = '下载异常：$e';
      notifyListeners();
    }
  }

  /// 取消或移除某个正在下载/失败的任务
  void cancelOrRemoveTask(String taskId) {
    final token = _cancelTokens.remove(taskId);
    if (token != null && !token.isCancelled) {
      token.cancel('用户取消下载');
    }
    _activeTasks.removeWhere((t) => t.taskId == taskId);
    notifyListeners();
  }

  /// 删除本地已下载的压缩包文件及记录（兼容仅存清单的跨设备同步记录）
  Future<void> deleteCompletedRecord(DownloadedModRecord rec) async {
    if (rec.localPath.isNotEmpty) {
      try {
        final f = File(rec.localPath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
    await settings.removeDownloadRecord(
      rec.localPath,
      syncRecordKey: rec.syncRecordKey,
    );
  }
}
