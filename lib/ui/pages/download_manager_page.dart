import 'dart:io';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';
import '../../services/download_manager_service.dart';
import '../../services/mod_export_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/settings_service.dart';
import '../widgets/mod_archive_install_helper.dart';

/// 全局下载管理页面：分为「正在下载」与「已完成」双标签，并支持导入外部压缩包一键安装与导出到本地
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
              actions: [
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () =>
                      ModArchiveInstallHelper.pickAndInstallExternalArchives(
                    context: context,
                    settingsService: settingsService,
                    installerService: installerService,
                    onOpenModDetail: onOpenModDetail,
                  ),
                  icon: const Icon(Icons.file_upload_outlined, size: 17),
                  label: const Text(
                    '导入本地包',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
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

  Widget _buildCompletedList(
    BuildContext context,
    List<DownloadedModRecord> completed,
  ) {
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
                    ? '在 MOD 详情页下载完成后，可在此一键装入 SMAPI；也可点击右上角导入外部下载的汉化/美化压缩包。'
                    : '在 MOD 详情页下载完成后，可在此一键解压安装；也可点击右上角导入外部下载的 ZIP/RAR/7Z 压缩包。',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: () =>
                    ModArchiveInstallHelper.pickAndInstallExternalArchives(
                  context: context,
                  settingsService: settingsService,
                  installerService: installerService,
                  onOpenModDetail: onOpenModDetail,
                ),
                icon: const Icon(Icons.file_upload_outlined, size: 17),
                label: const Text('导入外部压缩包一键安装'),
              ),
            ],
          ),
        ),
      );
    }

    final exportableRecords = completed
        .where((r) => r.localPath.isNotEmpty && File(r.localPath).existsSync())
        .toList();

    return Column(
      children: [
        if (exportableRecords.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .primaryContainer
                    .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.18),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_zip_outlined,
                    size: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      Platform.isAndroid
                          ? '本机可导出 ${exportableRecords.length} 个（存至 Download/StardewNW）'
                          : '本机可导出 ${exportableRecords.length} 个压缩包（自动补全后缀）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                    ),
                    onPressed: () =>
                        _exportAllCompletedMods(context, exportableRecords),
                    icon: const Icon(Icons.drive_file_move_outlined, size: 15),
                    label: const Text('全部导出', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
            itemCount: completed.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, idx) {
              final rec = completed[idx];
              final hasLocalZip =
                  rec.localPath.isNotEmpty && File(rec.localPath).existsSync();
              return Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
                      const SizedBox(height: 3),
                      Text(
                        '${rec.fileName}  •  ${DateFormat('yyyy-MM-dd HH:mm').format(rec.downloadedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      // 三个操作按钮紧凑集成在同一行，彻底告别换行拉长卡片高度
                      if (!hasLocalZip)
                        Row(
                          children: [
                            Expanded(
                              flex: 6,
                              child: FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                ),
                                onPressed:
                                    onOpenModDetail != null && rec.modId > 0
                                        ? () => onOpenModDetail!(rec.modId)
                                        : null,
                                icon: const Icon(
                                  Icons.cloud_download_outlined,
                                  size: 15,
                                ),
                                label: const Text(
                                  '去原 MOD 下载',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              flex: 4,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 6,
                                  ),
                                ),
                                onPressed: () =>
                                    downloadManager.deleteCompletedRecord(rec),
                                icon: const Icon(Icons.delete_outline, size: 15),
                                label: const Text(
                                  '移除记录',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ],
                        )
                      else
                        Row(
                          children: [
                            Expanded(
                              flex: 5,
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 6,
                                  ),
                                ),
                                onPressed: () =>
                                    ModArchiveInstallHelper.installArchive(
                                  context: context,
                                  record: rec,
                                  settingsService: settingsService,
                                  installerService: installerService,
                                  onOpenModDetail: onOpenModDetail,
                                ),
                                icon: Icon(
                                  Platform.isAndroid
                                      ? Icons.bolt_rounded
                                      : Icons.unarchive_outlined,
                                  size: 14.5,
                                ),
                                label: Text(
                                  Platform.isAndroid
                                      ? (rec.installed ? '重装 SMAPI' : '装入 SMAPI')
                                      : (rec.installed ? '重新安装' : '解压安装'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.8),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              flex: 3,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 6,
                                  ),
                                ),
                                onPressed: () =>
                                    _exportSingleCompletedMod(context, rec),
                                icon: const Icon(
                                  Icons.save_alt_rounded,
                                  size: 14.5,
                                ),
                                label: const Text(
                                  '导出',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.8),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              flex: 3,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 6,
                                  ),
                                ),
                                onPressed: () =>
                                    downloadManager.deleteCompletedRecord(rec),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 14.5,
                                ),
                                label: const Text(
                                  '删除',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.8),
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 导出单个已完成 MOD 压缩包到本地（Android 写入公共 Download/StardewNW，桌面端弹出另存为窗口）
  Future<void> _exportSingleCompletedMod(
    BuildContext context,
    DownloadedModRecord rec,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final res = await ModExportService.exportSingleMod(rec);
    if (!context.mounted || res.cancelled) return;
    if (res.exported) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('已导出至：${res.savedLocation}'),
          duration: const Duration(seconds: 4),
          action: (!Platform.isAndroid && res.targetDirectory.isNotEmpty)
              ? SnackBarAction(
                  label: '打开文件夹',
                  onPressed: () => ModExportService.openDirectoryInSystemExplorer(
                    res.targetDirectory,
                  ),
                )
              : null,
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(content: Text('导出失败：${res.errorMessage ?? "未知错误"}')),
      );
    }
  }

  /// 一键将当前所有本机存在的已下载 MOD 压缩包批量导出到本地
  Future<void> _exportAllCompletedMods(
    BuildContext context,
    List<DownloadedModRecord> targets,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final progressNotifier = ValueNotifier<({int done, int total, String name})>(
      (done: 0, total: targets.length, name: targets.first.modName),
    );
    bool dialogShown = false;

    try {
      if (Platform.isAndroid) {
        dialogShown = true;
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => ValueListenableBuilder(
            valueListenable: progressNotifier,
            builder: (_, st, _) => AlertDialog(
              title: const Text('正在批量导出到本地'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: st.total > 0 ? st.done / st.total : null,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '进度：${st.done} / ${st.total}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  if (st.name.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '当前：${st.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      }

      final res = await ModExportService.exportAllMods(
        targets,
        onProgress: (done, total, name) {
          progressNotifier.value = (done: done, total: total, name: name);
        },
      );

      if (dialogShown && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogShown = false;
      }
      if (!context.mounted || res.cancelled) return;

      if (res.successCount > 0) {
        final failTip = res.failedCount > 0 ? '（${res.failedCount} 个失败）' : '';
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '已成功导出 ${res.successCount} 个 MOD$failTip 至：${res.targetLocation}',
            ),
            duration: const Duration(seconds: 5),
            action: (!Platform.isAndroid && res.targetDirectory.isNotEmpty)
                ? SnackBarAction(
                    label: '打开文件夹',
                    onPressed: () =>
                        ModExportService.openDirectoryInSystemExplorer(
                      res.targetDirectory,
                    ),
                  )
                : null,
          ),
        );
      } else {
        messenger.showSnackBar(
          SnackBar(content: Text('批量导出失败：${res.firstError ?? "未导出任何文件"}')),
        );
      }
    } finally {
      if (dialogShown && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      progressNotifier.dispose();
    }
  }
}
