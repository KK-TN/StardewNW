import 'dart:io';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import '../../models/mod_models.dart';
import '../../services/android_storage_service.dart';
import '../../services/asset_patch_service.dart';
import '../../services/download_manager_service.dart';
import '../../services/installed_mod_matcher.dart';
import '../../services/mod_conflict_service.dart';
import '../../services/mod_export_service.dart';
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

  /// 纯资源覆盖补丁（无 manifest.json，如单张替换立绘/去纹身图，通吃 .zip/.rar/.7z）智能识别与一键覆写流程。
  /// 返回值：
  /// - `'handled'`：已作为覆盖补丁处理完毕（覆写成功或用户取消），无需再走普通解压安装；
  /// - `'fallback_normal'`：属于普通标准 SMAPI 模组，或用户执意按普通模组安装，继续原有安装流程。
  Future<String> _tryHandleAssetPatchInstall({
    required BuildContext context,
    required DownloadedModRecord rec,
    required Directory stagingDir,
    required String targetModsDir,
    required bool useAndroidShizuku,
    required bool canAccessModsDir,
  }) async {
    final inspection = await AssetPatchService.inspectStagingDir(stagingDir);
    if (!inspection.isAssetPatch || !context.mounted) {
      return 'fallback_normal';
    }

    final fileSummary = inspection.patchEntries
        .take(4)
        .map((e) => e.fileName)
        .join('、');
    final moreSuffix = inspection.patchEntries.length > 4
        ? ' 等共 ${inspection.patchEntries.length} 个文件'
        : '（共 ${inspection.patchEntries.length} 个文件）';

    // 未连接本地 Mods 目录 / 未开 Shizuku 时先给出明确提醒
    if (!canAccessModsDir || targetModsDir.trim().isEmpty) {
      final forceNormal = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.auto_fix_high_rounded, color: Color(0xFFD97706)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  '检测到图片/资源替换补丁',
                  style: TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: Text(
            '该压缩包不含 manifest.json，仅包含资源文件：$fileSummary$moreSuffix。\n\n'
            '此类补丁直接按普通 MOD 安装进游戏通常不会生效，需要覆盖到对应前置主 MOD 的子文件夹内。\n\n'
            '${Platform.isAndroid ? '请在「本地模组」开启 Shizuku 授权后，再回来点击安装，软件即可自动帮你查找并一键覆盖替换！' : '请先在「我的 → 设置」绑定游戏 Mods 目录，再回来点击安装即可自动查找并一键覆盖替换！'}',
            style: const TextStyle(fontSize: 13, height: 1.48),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('知道了'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仍按普通方式导入'),
            ),
          ],
        ),
      );
      return forceNormal == true ? 'fallback_normal' : 'handled';
    }

    final messenger = ScaffoldMessenger.of(context);
    List<PatchTargetCandidate> candidates = const [];
    try {
      candidates = await AssetPatchService.findMatchingInstalledMods(
        inspection: inspection,
        patchModName: '${rec.modName} ${rec.fileName}',
        modsDir: targetModsDir,
        useAndroidShizuku: useAndroidShizuku,
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('检索本地同名资源失败：$e')),
      );
    }
    if (!context.mounted) return 'handled';

    // 若自动按文件名反查未命中候选（例如全新新增文件或嵌套差异），拉取全部已装 MOD 供用户手动指定合并目标
    List<InstalledModSnapshot> fallbackInstalledMods = const [];
    if (candidates.isEmpty) {
      try {
        final scan = await InstalledModMatcher.scanLocalMods(settingsService);
        fallbackInstalledMods = List<InstalledModSnapshot>.from(scan.mods)
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
      } catch (_) {}
    }
    if (!context.mounted) return 'handled';

    int selectedIdx = 0;
    String? manualTargetFolder =
        fallbackInstalledMods.isNotEmpty ? fallbackInstalledMods.first.folderName : null;
    // 为每个候选记录用户微调后的覆盖路径（当同一 MOD 内有多个同名文件时可手动切换）
    final customRelPaths = <int, Map<String, String>>{};

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.auto_fix_high_rounded, color: Color(0xFF1B8A5A)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '检测到图片/资源替换补丁',
                    style: TextStyle(fontSize: 16),
                  ),
                ),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420, maxWidth: 440),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '压缩包无 manifest.json，含待替换文件：$fileSummary$moreSuffix。\n直接新建文件夹放进 Mods 不会生效，需精准覆盖到前置主 MOD 对应位置。',
                        style: const TextStyle(fontSize: 12, height: 1.42),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (candidates.isEmpty) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD97706).withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color:
                                const Color(0xFFD97706).withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          fallbackInstalledMods.isNotEmpty
                              ? '未自动匹配到同名原文件（可能是新增的汉化/补丁文件），你可以在下方手动选择要合并覆盖进去的目标已安装 MOD：'
                              : '暂未在当前 Mods 目录中找到包含同名原文件的已安装模组。\n\n请先下载并安装该补丁的「前置主 MOD」，装好后再回到这里点击安装，软件即可自动锁定位置并一键覆盖！',
                          style: const TextStyle(fontSize: 12.2, height: 1.45),
                        ),
                      ),
                      if (fallbackInstalledMods.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: manualTargetFolder,
                          decoration: const InputDecoration(
                            labelText: '选择目标已安装 MOD 目录',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          items: fallbackInstalledMods
                              .map(
                                (m) => DropdownMenuItem<String>(
                                  value: m.folderName,
                                  child: Text(
                                    '${m.name} (${m.folderName})',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) {
                            setDialogState(() => manualTargetFolder = v);
                          },
                        ),
                      ],
                    ] else ...[
                      Text(
                        '已为你找到 ${candidates.length} 个包含同名文件的已安装 MOD（默认选中最匹配项）：',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ...List.generate(candidates.length, (idx) {
                        final cand = candidates[idx];
                        final isSelected = idx == selectedIdx;
                        final overrides = customRelPaths[idx] ?? const {};
                        return InkWell(
                          borderRadius: BorderRadius.circular(9),
                          onTap: () => setDialogState(() => selectedIdx = idx),
                          child: Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF1B8A5A)
                                      .withValues(alpha: 0.08)
                                  : theme.colorScheme.surface,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFF1B8A5A)
                                    : theme.colorScheme.outlineVariant,
                                width: isSelected ? 1.5 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      isSelected
                                          ? Icons.radio_button_checked_rounded
                                          : Icons.radio_button_off_rounded,
                                      size: 18,
                                      color: isSelected
                                          ? const Color(0xFF1B8A5A)
                                          : theme.colorScheme.outline,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        cand.modDisplayName,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (idx == 0)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF1B8A5A),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          '最匹配',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    if (!cand.enabled) ...[
                                      const SizedBox(width: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme
                                              .surfaceContainerHighest,
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          '已禁用',
                                          style: TextStyle(fontSize: 10),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.only(left: 24, top: 2),
                                  child: Text(
                                    '目录：${cand.modFolderName}',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: theme.colorScheme.outline,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                ...cand.mappings.map((m) {
                                  final curTarget =
                                      overrides[m.zipEntryPath] ??
                                          m.targetRelPath;
                                  final choices =
                                      cand.ambiguousChoices[m.zipEntryPath];
                                  return Padding(
                                    padding: const EdgeInsets.only(
                                      left: 24,
                                      bottom: 3,
                                    ),
                                    child: choices != null &&
                                            choices.length > 1 &&
                                            isSelected
                                        ? Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${m.fileName}（发现多处同名，请选择覆写位置）：',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: theme.colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                              DropdownButton<String>(
                                                isExpanded: true,
                                                isDense: true,
                                                value: choices.contains(
                                                        curTarget)
                                                    ? curTarget
                                                    : choices.first,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: theme
                                                      .colorScheme.onSurface,
                                                ),
                                                items: choices
                                                    .map(
                                                      (c) => DropdownMenuItem(
                                                        value: c,
                                                        child: Text(
                                                          c,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                        ),
                                                      ),
                                                    )
                                                    .toList(),
                                                onChanged: (v) {
                                                  if (v == null) return;
                                                  setDialogState(() {
                                                    customRelPaths
                                                        .putIfAbsent(
                                                          idx,
                                                          () => <String,
                                                              String>{},
                                                        )[m.zipEntryPath] = v;
                                                  });
                                                },
                                              ),
                                            ],
                                          )
                                        : Text(
                                            '• ${m.fileName}  →  $curTarget',
                                            style: const TextStyle(
                                              fontSize: 11.2,
                                              height: 1.35,
                                            ),
                                          ),
                                  );
                                }),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'cancel'),
                child: const Text('取消'),
              ),
              if (candidates.isEmpty &&
                  onOpenModDetail != null &&
                  rec.modId > 0)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, 'open_mod'),
                  child: const Text('回原 MOD 装前置'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'normal'),
                child: const Text('按普通模组安装'),
              ),
              if (candidates.isNotEmpty)
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'patch'),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text('一键覆盖替换'),
                )
              else if (manualTargetFolder != null &&
                  manualTargetFolder!.isNotEmpty)
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'manual_patch'),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text('覆盖到所选 MOD'),
                ),
            ],
          );
        },
      ),
    );

    if (action == 'normal') return 'fallback_normal';
    if (action == 'open_mod') {
      if (onOpenModDetail != null && rec.modId > 0) {
        onOpenModDetail!(rec.modId);
      }
      return 'handled';
    }
    if (action == 'manual_patch' &&
        manualTargetFolder != null &&
        manualTargetFolder!.isNotEmpty) {
      final manualMappings = inspection.patchEntries
          .map(
            (e) => PatchFileMapping(
              zipEntryPath: e.rawEntryPath,
              fileName: e.fileName,
              targetRelPath: e.normalizedRelPath,
              exactSubpathMatch: true,
            ),
          )
          .toList();
      try {
        final replaced = await AssetPatchService.applyPatchFromStagingDir(
          modsDir: targetModsDir,
          stagingDir: stagingDir,
          targetModFolder: manualTargetFolder!,
          mappings: manualMappings,
          useAndroidShizuku: useAndroidShizuku,
        );
        if (replaced <= 0) {
          throw Exception('未成功写入覆盖文件（返回码 $replaced）');
        }
        await settingsService.markInstalled(rec.localPath);
        settingsService.notifyLocalModsMutated();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '覆盖成功！已将 $replaced 个文件写入「$manualTargetFolder」，本地模组状态已同步刷新。',
            ),
          ),
        );
      } catch (e) {
        messenger.showSnackBar(
          SnackBar(content: Text('补丁覆盖失败：$e')),
        );
      }
      return 'handled';
    }
    if (action != 'patch' || candidates.isEmpty) return 'handled';

    final chosen = candidates[selectedIdx];
    final overrides = customRelPaths[selectedIdx] ?? const {};
    final finalMappings = chosen.mappings
        .map(
          (m) => PatchFileMapping(
            zipEntryPath: m.zipEntryPath,
            fileName: m.fileName,
            targetRelPath: overrides[m.zipEntryPath] ?? m.targetRelPath,
            exactSubpathMatch: m.exactSubpathMatch,
          ),
        )
        .toList();

    try {
      final replaced = await AssetPatchService.applyPatchFromStagingDir(
        modsDir: targetModsDir,
        stagingDir: stagingDir,
        targetModFolder: chosen.modFolderName,
        mappings: finalMappings,
        useAndroidShizuku: useAndroidShizuku,
      );
      if (replaced <= 0) {
        throw Exception('未成功写入覆盖文件（返回码 $replaced）');
      }
      await settingsService.markInstalled(rec.localPath);
      settingsService.notifyLocalModsMutated();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '覆盖成功！已将 $replaced 个补丁文件精准替换到「${chosen.modDisplayName}」，进游戏即生效。',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('补丁覆盖失败：$e')),
      );
    }
    return 'handled';
  }

  /// 带 manifest.json 的覆写式汉化/更新包检测：
  /// 许多社区汉化作者直接复制原 MOD 目录结构（保留与原 MOD 相同的 UniqueID，但修改了外层文件夹名），
  /// 若直接按普通模组安装会变成两个同 UniqueID 冲突目录、不弹任何提示且原 MOD 依然缺汉化。
  /// 此检测会主动弹出确认框，一键将补丁内全部文件精准合并覆盖到已有原 MOD 目录内！
  Future<String> _tryHandleSameUniqueIdOverlayInstall({
    required BuildContext context,
    required DownloadedModRecord rec,
    required Directory stagingDir,
    required String targetModsDir,
    required bool useAndroidShizuku,
    required bool canAccessModsDir,
  }) async {
    if (!canAccessModsDir || targetModsDir.trim().isEmpty) {
      return 'fallback_normal';
    }
    final packages = await AssetPatchService.inspectStagingModPackages(stagingDir);
    if (packages.isEmpty || !context.mounted) {
      return 'fallback_normal';
    }

    final scan = await InstalledModMatcher.scanLocalMods(settingsService);
    if (scan.mods.isEmpty || !context.mounted) {
      return 'fallback_normal';
    }

    // 建立本地已装 MOD 的 UniqueID(小写) -> InstalledModSnapshot 映射（兼容多子组件大扩展包）
    final localByUid = <String, InstalledModSnapshot>{};
    for (final m in scan.mods) {
      final uid = m.uniqueId.trim().toLowerCase();
      if (uid.isNotEmpty) {
        localByUid[uid] = m;
      }
      for (final subUid in m.probe.allUniqueIds) {
        final lower = subUid.trim().toLowerCase();
        if (lower.isNotEmpty) {
          localByUid.putIfAbsent(lower, () => m);
        }
      }
    }

    final matchedPairs =
        <({StagingModPackage pkg, InstalledModSnapshot target})>[];
    for (final pkg in packages) {
      final uid = pkg.uniqueId.trim().toLowerCase();
      if (uid.isEmpty) continue;
      final existing = localByUid[uid];
      if (existing != null) {
        matchedPairs.add((pkg: pkg, target: existing));
      }
    }
    if (matchedPairs.isEmpty || !context.mounted) {
      return 'fallback_normal';
    }

    final isLikelyTranslationOrOverlay = matchedPairs.any(
      (pair) =>
          pair.pkg.hasChineseFiles ||
          pair.pkg.folderName.toLowerCase() !=
              pair.target.folderName.toLowerCase() ||
          RegExp(r'(chinese|中文|汉化|漢化|patch|覆盖|补丁)', caseSensitive: false)
              .hasMatch('${rec.modName} ${rec.fileName}'),
    );

    final messenger = ScaffoldMessenger.of(context);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Row(
            children: [
              Icon(
                isLikelyTranslationOrOverlay
                    ? Icons.translate_rounded
                    : Icons.system_update_alt_rounded,
                color: const Color(0xFF1B8A5A),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isLikelyTranslationOrOverlay
                      ? '检测到同 MOD 覆盖/汉化包'
                      : '检测到已安装的同 MOD 更新包',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 380, maxWidth: 440),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '该压缩包内的 UniqueID 与你本地已安装的 MOD 完全一致。若直接新建文件夹安装会导致 SMAPI 报重复冲突红字，建议直接合并覆盖进原 MOD 目录：',
                    style: TextStyle(
                      fontSize: 12.2,
                      height: 1.45,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...matchedPairs.map((pair) {
                    final previewFiles = pair.pkg.fileRelPaths
                        .take(4)
                        .join('、');
                    final extra = pair.pkg.fileRelPaths.length > 4
                        ? ' 等 ${pair.pkg.fileRelPaths.length} 个文件'
                        : '（共 ${pair.pkg.fileRelPaths.length} 个文件）';
                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1B8A5A).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFF1B8A5A).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '目标 MOD：${pair.target.name}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '覆盖到目录：${pair.target.folderName}',
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '写入文件：$previewFiles$extra',
                            style: const TextStyle(fontSize: 11.5, height: 1.35),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'normal'),
              child: const Text('仍独立安装'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'merge'),
              icon: const Icon(Icons.bolt_rounded, size: 16),
              label: const Text('合并覆盖到原 MOD'),
            ),
          ],
        );
      },
    );

    if (action == 'normal') return 'fallback_normal';
    if (action != 'merge') return 'handled';

    try {
      int totalWritten = 0;
      final matchedUids = <String>{};
      for (final pair in matchedPairs) {
        matchedUids.add(pair.pkg.uniqueId.trim().toLowerCase());
        totalWritten += await AssetPatchService.mergeModPackageIntoExisting(
          modsDir: targetModsDir,
          stagingDir: stagingDir,
          pkg: pair.pkg,
          targetModFolder: pair.target.folderName,
          useAndroidShizuku: useAndroidShizuku,
        );
      }
      // 若压缩包里还附带其他尚未安装的子组件，顺手装入 Mods 避免漏掉组件
      for (final pkg in packages) {
        final uid = pkg.uniqueId.trim().toLowerCase();
        if (uid.isNotEmpty && matchedUids.contains(uid)) continue;
        final destName = pkg.folderName.isNotEmpty
            ? pkg.folderName
            : p.basenameWithoutExtension(rec.localPath);
        totalWritten += await AssetPatchService.mergeModPackageIntoExisting(
          modsDir: targetModsDir,
          stagingDir: stagingDir,
          pkg: pkg,
          targetModFolder: destName,
          useAndroidShizuku: useAndroidShizuku,
        );
      }

      if (totalWritten <= 0) {
        throw Exception('未写入任何覆盖文件');
      }
      await settingsService.markInstalled(rec.localPath);
      settingsService.notifyLocalModsMutated();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '覆盖成功！已合并写入 $totalWritten 个文件到原 MOD 目录，本地模组状态已自动刷新。',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('合并覆盖失败：$e')),
      );
    }
    return 'handled';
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

    final exportableRecords = completed
        .where((r) => r.localPath.isNotEmpty && File(r.localPath).existsSync())
        .toList();

    return Column(
      children: [
        if (exportableRecords.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .primaryContainer
                    .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(12),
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
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '本机可导出 ${exportableRecords.length} 个 MOD 压缩包',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          Platform.isAndroid
                              ? '将自动补全后缀并导出至 内部存储/Download/StardewNW'
                              : '可自选文件夹批量保存，自动补全可读名称与压缩包后缀',
                          style: TextStyle(
                            fontSize: 11,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                    ),
                    onPressed: () =>
                        _exportAllCompletedMods(context, exportableRecords),
                    icon: const Icon(Icons.drive_file_move_outlined, size: 16),
                    label: const Text('全部导出', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: ListView.separated(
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
                          final targetDir = (modsDir.isNotEmpty &&
                                  !modsDir.startsWith('content://') &&
                                  !modsDir.endsWith(
                                    'abc.smapi.gameloader/files/mods',
                                  ))
                              ? modsDir
                              : AndroidStorageService.smapiDefaultModsDir;
                          if (!context.mounted) return;

                          // 统一全格式解包到暂存目录（完整支持 .zip / .rar[含RAR5] / .7z）
                          Directory? stagingDir;
                          try {
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('正在解包并检测压缩包结构（支持 ZIP/RAR/7Z）...'),
                                duration: Duration(seconds: 2),
                              ),
                            );
                            stagingDir = await AssetPatchService
                                .extractArchiveToStagingDir(rec.localPath);
                            if (!context.mounted) return;

                            // 预检是否为「纯图片/资源替换补丁」（无 manifest.json）
                            final patchStatus =
                                await _tryHandleAssetPatchInstall(
                              context: context,
                              rec: rec,
                              stagingDir: stagingDir,
                              targetModsDir: targetDir,
                              useAndroidShizuku: shizuku == ShizukuStatus.ready,
                              canAccessModsDir: shizuku == ShizukuStatus.ready,
                            );
                            if (patchStatus == 'handled' || !context.mounted) {
                              return;
                            }

                            // 预检是否为「带同 UniqueID 的覆盖式汉化/更新包」
                            final overlayStatus =
                                await _tryHandleSameUniqueIdOverlayInstall(
                              context: context,
                              rec: rec,
                              stagingDir: stagingDir,
                              targetModsDir: targetDir,
                              useAndroidShizuku: shizuku == ShizukuStatus.ready,
                              canAccessModsDir: shizuku == ShizukuStatus.ready,
                            );
                            if (overlayStatus == 'handled' || !context.mounted) {
                              return;
                            }

                            if (shizuku == ShizukuStatus.ready) {
                              final fallbackName =
                                  p.basenameWithoutExtension(rec.localPath);
                              final count = await AndroidStorageService
                                  .shizukuInstallFromStagingDir(
                                stagingDir: stagingDir.path,
                                fallbackFolderName: fallbackName,
                                modsDir: targetDir,
                              );
                              if (count <= 0) {
                                throw Exception('未写入任何有效文件（错误码 $count）');
                              }
                              await settingsService.markInstalled(rec.localPath);
                              settingsService.notifyLocalModsMutated();
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    '已直接装入 SMAPI 手机版（共写入 $count 个文件）！进游戏即可生效。',
                                  ),
                                ),
                              );
                            } else {
                              // 未启动 Shizuku 时自动回退为分享给 SMAPI Launcher 导入
                              await installerService.shareZipToAndroidSmapi(
                                rec.localPath,
                                rec.modName,
                              );
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    '提示：在「本地模组」开启 Shizuku 后，点此即可直接静默装入 ZIP/RAR/7Z 无需分享。',
                                  ),
                                ),
                              );
                            }
                          } catch (e) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('安装失败：$e')),
                            );
                          } finally {
                            if (stagingDir != null) {
                              try {
                                if (await stagingDir.exists()) {
                                  await stagingDir.delete(recursive: true);
                                }
                              } catch (_) {}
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

                          Directory? stagingDir;
                          try {
                            stagingDir = await AssetPatchService
                                .extractArchiveToStagingDir(rec.localPath);
                            if (!context.mounted) return;

                            // 预检是否为「纯图片/资源替换补丁」（无 manifest.json）
                            final patchStatus =
                                await _tryHandleAssetPatchInstall(
                              context: context,
                              rec: rec,
                              stagingDir: stagingDir,
                              targetModsDir: modsDir,
                              useAndroidShizuku: false,
                              canAccessModsDir: modsDir.trim().isNotEmpty &&
                                  Directory(modsDir).existsSync(),
                            );
                            if (patchStatus == 'handled' || !context.mounted) {
                              return;
                            }

                            // 预检是否为「带同 UniqueID 的覆盖式汉化/更新包」
                            final overlayStatus =
                                await _tryHandleSameUniqueIdOverlayInstall(
                              context: context,
                              rec: rec,
                              stagingDir: stagingDir,
                              targetModsDir: modsDir,
                              useAndroidShizuku: false,
                              canAccessModsDir: modsDir.trim().isNotEmpty &&
                                  Directory(modsDir).existsSync(),
                            );
                            if (overlayStatus == 'handled' || !context.mounted) {
                              return;
                            }

                            final msg =
                                await installerService.extractZipToModsDir(
                              zipPath: rec.localPath,
                              modsDirPath: modsDir,
                              existingStagingDir: stagingDir,
                            );
                            await settingsService.markInstalled(rec.localPath);
                            settingsService.notifyLocalModsMutated();
                            messenger.showSnackBar(SnackBar(content: Text(msg)));
                          } catch (e) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('安装失败：$e')),
                            );
                          } finally {
                            if (stagingDir != null) {
                              try {
                                if (await stagingDir.exists()) {
                                  await stagingDir.delete(recursive: true);
                                }
                              } catch (_) {}
                            }
                          }
                        },
                        icon: const Icon(Icons.unarchive_outlined, size: 16),
                        label: Text(rec.installed ? '重新解压安装' : '一键解压安装'),
                      ),
                    if (hasLocalZip)
                      OutlinedButton.icon(
                        onPressed: () => _exportSingleCompletedMod(context, rec),
                        icon: const Icon(Icons.save_alt_rounded, size: 16),
                        label: const Text('导出到本地'),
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
      // 桌面端先弹目录选择窗，避免进度弹窗遮挡系统对话框；Android 直接显示进度条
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
