import 'dart:io';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';
import '../../services/android_storage_service.dart';
import '../../services/download_manager_service.dart';
import '../../services/installed_mod_matcher.dart';
import '../../services/mod_conflict_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/settings_service.dart';

/// 全局下载管理页面：分为「正在下载」与「已完成」双标签
class DownloadManagerPage extends StatelessWidget {
  const DownloadManagerPage({
    super.key,
    required this.downloadManager,
    required this.settingsService,
    required this.installerService,
    this.onOpenModDetail,
  });

  final DownloadManagerService downloadManager;
  final SettingsService settingsService;
  final ModInstallerService installerService;
  final void Function(int modId)? onOpenModDetail;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([downloadManager, settingsService]),
      builder: (context, _) {
        final active = downloadManager.activeTasks;
        final completed = settingsService.downloads;

        return DefaultTabController(
          length: 2,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('下载管理'),
              bottom: TabBar(
                tabs: [
                  Tab(text: '正在下载 (${active.length})'),
                  Tab(text: '已完成 (${completed.length})'),
                ],
              ),
            ),
            body: TabBarView(
              children: [
                _buildActiveList(context, active),
                _buildCompletedList(context, completed),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildActiveList(
    BuildContext context,
    List<ActiveDownloadTask> tasks,
  ) {
    if (tasks.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_done_outlined, size: 52),
            SizedBox(height: 12),
            Text('当前没有正在下载的 MOD'),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final t = tasks[idx];
        final isFailed = t.status == DownloadTaskStatus.failed;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        t.modName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: isFailed ? '移除' : '取消下载',
                      icon: Icon(
                        isFailed ? Icons.delete_outline : Icons.close_rounded,
                        size: 20,
                      ),
                      onPressed: () =>
                          downloadManager.cancelOrRemoveTask(t.taskId),
                    ),
                  ],
                ),
                Text(
                  t.fileName,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                if (!isFailed) ...[
                  LinearProgressIndicator(
                    value: t.progress > 0 ? t.progress : null,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text(
                        t.formattedProgressSize,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const Spacer(),
                      Text(
                        '${(t.progress * 100).toStringAsFixed(1)}%',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ],
                  ),
                ] else
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          t.errorMessage ?? '下载失败',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                        ),
                        onPressed: () => downloadManager.retryTask(t.taskId),
                        icon: const Icon(Icons.refresh_rounded, size: 15),
                        label: const Text('重试', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 装入游戏前自动检索本地已装 MOD 冲突（防止同时装入互斥模组）
  Future<bool> _confirmInstallIfConflict(
    BuildContext context,
    DownloadedModRecord rec,
  ) async {
    final scan = await InstalledModMatcher.scanLocalMods(settingsService);
    final activeHits = ModConflictService.detectQuickConflictsForRecord(
      modId: rec.modId,
      modName: rec.modName,
      localScan: scan,
      installedDownloads: settingsService.downloads,
    ).where((c) => !c.isCurrentlyDisabled).toList();
    if (activeHits.isEmpty || !context.mounted) return true;

    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '装入前冲突提醒（${activeHits.length} 项）',
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('即将装入的「${rec.modName}」与以下本地已启用模组存在冲突：'),
              const SizedBox(height: 8),
              ...activeHits.map(
                (h) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '• [${h.severity.label}] ${h.conflictingModName}（${h.sourceLabel}）：${h.reason}',
                    style: const TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('暂不装入'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('仍要装入'),
          ),
        ],
      ),
    );
    return proceed == true;
  }

  Widget _buildCompletedList(
    BuildContext context,
    List<DownloadedModRecord> completed,
  ) {
    final modsDir = settingsService.settings.gameModsDir;

    if (completed.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.folder_zip_outlined, size: 52),
              const SizedBox(height: 12),
              const Text('暂无已下载完成的 MOD 压缩包'),
              const SizedBox(height: 6),
              Text(
                Platform.isAndroid
                    ? '在 MOD 详情页下载完成后，可在此一键交给 SMAPI 手机版导入安装。'
                    : '在 MOD 详情页下载完成后，可在此一键解压安装到星露谷 Mods 目录。',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: completed.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final rec = completed[idx];
        final hasLocalZip =
            rec.localPath.isNotEmpty && File(rec.localPath).existsSync();
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: onOpenModDetail != null && rec.modId > 0
                            ? () => onOpenModDetail!(rec.modId)
                            : null,
                        child: Text(
                          rec.modName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (!hasLocalZip)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          '云端记录',
                          style: TextStyle(
                            color: Colors.blue,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    else if (rec.installed)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          '已安装',
                          style: TextStyle(
                            color: Colors.green,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (onOpenModDetail != null && rec.modId > 0) ...[
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => onOpenModDetail!(rec.modId),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '原 MOD',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.open_in_new_rounded,
                                size: 11,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${rec.fileName}  •  ${DateFormat('yyyy-MM-dd HH:mm').format(rec.downloadedAt)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!hasLocalZip)
                      FilledButton.tonalIcon(
                        onPressed: onOpenModDetail != null && rec.modId > 0
                            ? () => onOpenModDetail!(rec.modId)
                            : null,
                        icon: const Icon(Icons.cloud_download_outlined,
                            size: 16),
                        label: const Text('前往原 MOD 重新下载'),
                      )
                    else if (Platform.isAndroid)
                      FilledButton.icon(
                        onPressed: () async {
                          final okToInstall =
                              await _confirmInstallIfConflict(context, rec);
                          if (!okToInstall || !context.mounted) return;
                          final messenger = ScaffoldMessenger.of(context);
                          final shizuku =
                              await AndroidStorageService.getShizukuStatus();
                          if (shizuku == ShizukuStatus.ready) {
                            try {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('正在通过 Shizuku 直接解压装入 SMAPI...'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                              final targetDir = (modsDir.isNotEmpty &&
                                      !modsDir.startsWith('content://') &&
                                      !modsDir.endsWith(
                                        'abc.smapi.gameloader/files/mods',
                                      ))
                                  ? modsDir
                                  : AndroidStorageService.smapiDefaultModsDir;
                              final count = await AndroidStorageService
                                  .shizukuExtractZip(
                                zipPath: rec.localPath,
                                modsDir: targetDir,
                              );
                              if (count < 0) {
                                throw Exception('压缩包不存在或无法写入目录（错误码 $count）');
                              }
                              await settingsService.markInstalled(rec.localPath);
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    '已直接装入 SMAPI 手机版（共解压 $count 个文件）！进游戏即可生效。',
                                  ),
                                ),
                              );
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(content: Text('Shizuku 安装失败：$e')),
                              );
                            }
                          } else {
                            // 未启动 Shizuku 时自动回退为分享给 SMAPI Launcher 导入
                            try {
                              await installerService.shareZipToAndroidSmapi(
                                rec.localPath,
                                rec.modName,
                              );
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    '提示：在「本地模组」开启 Shizuku 后，点此即可直接静默装入游戏无需分享。',
                                  ),
                                ),
                              );
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(e.toString())),
                              );
                            }
                          }
                        },
                        icon: const Icon(Icons.bolt_rounded, size: 16),
                        label: Text(rec.installed ? '重新装入 SMAPI' : '一键装入 SMAPI'),
                      )
                    else
                      FilledButton.icon(
                        onPressed: () async {
                          final okToInstall =
                              await _confirmInstallIfConflict(context, rec);
                          if (!okToInstall || !context.mounted) return;
                          final messenger = ScaffoldMessenger.of(context);
                          try {
                            final msg =
                                await installerService.extractZipToModsDir(
                              zipPath: rec.localPath,
                              modsDirPath: modsDir,
                            );
                            await settingsService.markInstalled(rec.localPath);
                            messenger.showSnackBar(SnackBar(content: Text(msg)));
                          } catch (e) {
                            messenger.showSnackBar(
                              SnackBar(content: Text(e.toString())),
                            );
                          }
                        },
                        icon: const Icon(Icons.unarchive_outlined, size: 16),
                        label: Text(rec.installed ? '重新解压安装' : '一键解压安装'),
                      ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          downloadManager.deleteCompletedRecord(rec),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: Text(hasLocalZip ? '删除压缩包' : '移除记录'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
