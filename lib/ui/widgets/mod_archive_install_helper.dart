import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import '../../models/mod_models.dart';
import '../../services/android_storage_service.dart';
import '../../services/asset_patch_service.dart';
import '../../services/installed_mod_matcher.dart';
import '../../services/local_mod_health_service.dart';
import '../../services/mod_conflict_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/settings_service.dart';

/// 统一的 MOD 压缩包安装引擎（供「下载管理」与「导入外部本地压缩包」共享）：
/// 1. 通吃 .zip / .rar（含 RAR5）/ .7z；
/// 2. 自动执行装入前冲突预警；
/// 3. 自动识别纯图片/资源覆盖补丁并弹出目标主 MOD 精准替换窗口；
/// 4. 自动识别同 UniqueID 覆盖式汉化/更新包并弹出原目录合并覆盖窗口；
/// 5. Android Shizuku 就绪直接静默装入 SMAPI，Windows 直接解压至绑定的 Mods 目录。
class ModArchiveInstallHelper {
  /// 从手机或电脑本地任意目录选择一个或多个外部压缩包（.zip / .rar / .7z）并依次执行智能安装
  static Future<int> pickAndInstallExternalArchives({
    required BuildContext context,
    required SettingsService settingsService,
    required ModInstallerService installerService,
    void Function(int modId)? onOpenModDetail,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要安装的 MOD 压缩包（支持多选 ZIP / RAR / 7Z）',
      type: FileType.custom,
      allowedExtensions: const ['zip', 'rar', '7z'],
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty || !context.mounted) {
      return 0;
    }

    final validPaths = result.files
        .map((f) => (f.path ?? '').trim())
        .where((path) => path.isNotEmpty && File(path).existsSync())
        .toList();
    if (validPaths.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('未能读取所选压缩包文件路径，请重新选择。')),
      );
      return 0;
    }

    int installedCount = 0;
    for (int i = 0; i < validPaths.length; i++) {
      if (!context.mounted) break;
      final archivePath = validPaths[i];
      final fileName = p.basename(archivePath);
      final baseName = p.basenameWithoutExtension(archivePath);
      final syntheticRec = DownloadedModRecord(
        modId: 0,
        modName: baseName,
        fileName: fileName,
        localPath: archivePath,
        downloadedAt: DateTime.now(),
        installed: false,
      );
      final ok = await installArchive(
        context: context,
        record: syntheticRec,
        settingsService: settingsService,
        installerService: installerService,
        onOpenModDetail: onOpenModDetail,
        markInDownloads: false,
        batchTag: validPaths.length > 1
            ? '(${i + 1}/${validPaths.length}) '
            : '',
      );
      if (ok) installedCount++;
    }
    return installedCount;
  }

  /// 对指定路径的 MOD 压缩包执行全流程智能安装，返回是否实际完成了装入
  static Future<bool> installArchive({
    required BuildContext context,
    required DownloadedModRecord record,
    required SettingsService settingsService,
    required ModInstallerService installerService,
    void Function(int modId)? onOpenModDetail,
    bool markInDownloads = true,
    String batchTag = '',
  }) async {
    final okToInstall =
        await _confirmInstallIfConflict(context, record, settingsService);
    if (!okToInstall || !context.mounted) return false;

    final messenger = ScaffoldMessenger.of(context);
    final modsDir = settingsService.settings.gameModsDir.trim();

    if (Platform.isAndroid) {
      final shizuku = await AndroidStorageService.getShizukuStatus();
      final targetDir = (modsDir.isNotEmpty &&
              !modsDir.startsWith('content://') &&
              !modsDir.endsWith('abc.smapi.gameloader/files/mods'))
          ? modsDir
          : AndroidStorageService.smapiDefaultModsDir;
      if (!context.mounted) return false;

      Directory? stagingDir;
      try {
        messenger.showSnackBar(
          SnackBar(
            content: Text('$batchTag正在解包并检测压缩包结构（支持 ZIP/RAR/7Z）...'),
            duration: const Duration(seconds: 2),
          ),
        );
        stagingDir =
            await AssetPatchService.extractArchiveToStagingDir(record.localPath);
        if (!context.mounted) return false;

        final patchStatus = await _tryHandleAssetPatchInstall(
          context: context,
          rec: record,
          stagingDir: stagingDir,
          targetModsDir: targetDir,
          useAndroidShizuku: shizuku == ShizukuStatus.ready,
          canAccessModsDir: shizuku == ShizukuStatus.ready,
          settingsService: settingsService,
          onOpenModDetail: onOpenModDetail,
          markInDownloads: markInDownloads,
        );
        if (patchStatus == 'installed') return true;
        if (patchStatus == 'cancelled' || !context.mounted) return false;

        final overlayStatus = await _tryHandleSameUniqueIdOverlayInstall(
          context: context,
          rec: record,
          stagingDir: stagingDir,
          targetModsDir: targetDir,
          useAndroidShizuku: shizuku == ShizukuStatus.ready,
          canAccessModsDir: shizuku == ShizukuStatus.ready,
          settingsService: settingsService,
          markInDownloads: markInDownloads,
        );
        if (overlayStatus == 'installed') return true;
        if (overlayStatus == 'cancelled' || !context.mounted) return false;

        if (shizuku == ShizukuStatus.ready) {
          final rawFallback = record.fileName.trim().isNotEmpty
              ? p.basenameWithoutExtension(record.fileName.trim())
              : (record.modName.trim().isNotEmpty
                  ? record.modName.trim()
                  : p.basenameWithoutExtension(record.localPath));
          final fallbackName = rawFallback
              .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
              .trim();
          final count =
              await AndroidStorageService.shizukuInstallFromStagingDir(
            stagingDir: stagingDir.path,
            fallbackFolderName:
                fallbackName.isNotEmpty ? fallbackName : 'InstalledMod',
            modsDir: targetDir,
          );
          if (count <= 0) {
            final reason = switch (count) {
              -2 => '暂存解压目录不存在',
              -3 => 'Shizuku 进程暂无权读取解压目录，请尝试重启 Shizuku 或重新下载',
              -4 => '压缩包解压后内部无有效文件',
              _ => '未写入任何有效文件（错误码 $count）',
            };
            throw Exception(reason);
          }
          if (markInDownloads) {
            await settingsService.markInstalled(record.localPath);
          }
          settingsService.notifyLocalModsMutated();
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                '$batchTag已直接装入 SMAPI 手机版（共写入 $count 个文件）！进游戏即可生效。',
              ),
            ),
          );
          return true;
        } else {
          await installerService.shareZipToAndroidSmapi(
            record.localPath,
            record.modName,
          );
          messenger.showSnackBar(
            const SnackBar(
              content: Text(
                '提示：在「本地模组」开启 Shizuku 后，即可直接静默装入 ZIP/RAR/7Z 无需分享。',
              ),
            ),
          );
          return true;
        }
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text('$batchTag安装失败：$e')));
        return false;
      } finally {
        if (stagingDir != null) {
          try {
            if (await stagingDir.exists()) {
              await stagingDir.delete(recursive: true);
            }
          } catch (_) {}
        }
      }
    }

    // Windows / 桌面端安装路径
    Directory? stagingDir;
    try {
      stagingDir =
          await AssetPatchService.extractArchiveToStagingDir(record.localPath);
      if (!context.mounted) return false;

      final canAccess =
          modsDir.isNotEmpty && Directory(modsDir).existsSync();
      final patchStatus = await _tryHandleAssetPatchInstall(
        context: context,
        rec: record,
        stagingDir: stagingDir,
        targetModsDir: modsDir,
        useAndroidShizuku: false,
        canAccessModsDir: canAccess,
        settingsService: settingsService,
        onOpenModDetail: onOpenModDetail,
        markInDownloads: markInDownloads,
      );
      if (patchStatus == 'installed') return true;
      if (patchStatus == 'cancelled' || !context.mounted) return false;

      final overlayStatus = await _tryHandleSameUniqueIdOverlayInstall(
        context: context,
        rec: record,
        stagingDir: stagingDir,
        targetModsDir: modsDir,
        useAndroidShizuku: false,
        canAccessModsDir: canAccess,
        settingsService: settingsService,
        markInDownloads: markInDownloads,
      );
      if (overlayStatus == 'installed') return true;
      if (overlayStatus == 'cancelled' || !context.mounted) return false;

      final msg = await installerService.extractZipToModsDir(
        zipPath: record.localPath,
        modsDirPath: modsDir,
        existingStagingDir: stagingDir,
      );
      if (markInDownloads) {
        await settingsService.markInstalled(record.localPath);
      }
      settingsService.notifyLocalModsMutated();
      messenger.showSnackBar(SnackBar(content: Text('$batchTag$msg')));
      return true;
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$batchTag安装失败：$e')));
      return false;
    } finally {
      if (stagingDir != null) {
        try {
          if (await stagingDir.exists()) {
            await stagingDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
  }

  /// 纯资源覆盖补丁（无 manifest.json）智能识别与覆写弹窗
  /// 返回值：`'installed'` | `'cancelled'` | `'fallback_normal'`
  static Future<String> _tryHandleAssetPatchInstall({
    required BuildContext context,
    required DownloadedModRecord rec,
    required Directory stagingDir,
    required String targetModsDir,
    required bool useAndroidShizuku,
    required bool canAccessModsDir,
    required SettingsService settingsService,
    required bool markInDownloads,
    void Function(int modId)? onOpenModDetail,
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
      return forceNormal == true ? 'fallback_normal' : 'cancelled';
    }

    final messenger = ScaffoldMessenger.of(context);

    // 扫描已安装本地 MOD（用于识别 Portraiture #999 框架目录 & 手动选择目标 MOD 兜底）
    List<InstalledModSnapshot> allInstalledMods = const [];
    try {
      final scan = await InstalledModMatcher.scanLocalMods(settingsService);
      allInstalledMods = List<InstalledModSnapshot>.from(scan.mods)
        ..sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
    } catch (_) {}
    if (!context.mounted) return 'cancelled';

    // 检测本地是否已安装 Portraiture (#999 画像框架)，专门处理无 manifest.json 的纯 PNG 高清立绘包（如 #15234 Portraits）
    InstalledModSnapshot? installedPortraiture;
    for (final m in allInstalledMods) {
      final uidLower = m.uniqueId.trim().toLowerCase();
      final nameLower = m.name.toLowerCase();
      final folderLower =
          m.folderName.replaceFirst(RegExp(r'^\.+'), '').toLowerCase();
      if (m.nexusId == 999 ||
          uidLower == 'platonymous.portraiture' ||
          nameLower == 'portraiture' ||
          folderLower == 'portraiture') {
        installedPortraiture = m;
        break;
      }
    }

    final rawPackName = (rec.fileName.trim().isNotEmpty
            ? p.basenameWithoutExtension(rec.fileName.trim())
            : rec.modName.trim())
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .trim();
    final portraiturePackName =
        rawPackName.isNotEmpty ? rawPackName : 'CustomPortraits';

    List<PatchTargetCandidate> candidates = const [];
    try {
      candidates = await AssetPatchService.findMatchingInstalledMods(
        inspection: inspection,
        patchModName: '${rec.modName} ${rec.fileName}',
        modsDir: targetModsDir,
        useAndroidShizuku: useAndroidShizuku,
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('检索本地同名资源失败：$e')));
    }
    if (!context.mounted) return 'cancelled';

    final fallbackInstalledMods = allInstalledMods;

    int selectedIdx = 0;
    String? manualTargetFolder = fallbackInstalledMods.isNotEmpty
        ? fallbackInstalledMods.first.folderName
        : null;
    final customRelPaths = <int, Map<String, String>>{};

    final dialogTitle = inspection.isPortraiturePack
        ? '检测到 Portraiture 高清肖像包'
        : (inspection.isXnbGameContentPatch
            ? '检测到 .xnb 原版游戏替换包'
            : '检测到图片/资源替换补丁');

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          return AlertDialog(
            title: Row(
              children: [
                Icon(
                  inspection.isXnbGameContentPatch
                      ? Icons.warning_amber_rounded
                      : Icons.auto_fix_high_rounded,
                  color: inspection.isXnbGameContentPatch
                      ? const Color(0xFFD97706)
                      : const Color(0xFF1B8A5A),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dialogTitle,
                    style: const TextStyle(fontSize: 16),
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
                        inspection.isPortraiturePack
                            ? '压缩包内为 ${inspection.patchEntries.length} 张纯 PNG 角色立绘（无 manifest.json）。直接放进 Mods 根目录会被 SMAPI 报「目录结构错误」，必须装进 Portraiture/Portraits 子目录！'
                            : (inspection.isXnbGameContentPatch
                                ? '压缩包内全是 .xnb 原版游戏文件（$fileSummary$moreSuffix），属于电脑端直接覆盖游戏本体 Content 目录的老式补丁。\n手机版与 SMAPI 均无法将其直接装入 Mods（必报「目录结构错误」），建议改用 Content Patcher 或 Portraiture 版美化！'
                                : '压缩包无 manifest.json，含待替换文件：$fileSummary$moreSuffix。\n直接新建文件夹放进 Mods 不会生效且会报「目录结构错误」，需精准覆盖到前置主 MOD 对应位置。'),
                        style: const TextStyle(fontSize: 12, height: 1.42),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (inspection.isPortraiturePack) ...[
                      if (installedPortraiture != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1B8A5A).withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color:
                                  const Color(0xFF1B8A5A).withValues(alpha: 0.38),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '已自动检测到本机 Portraiture 框架（${installedPortraiture.folderName}）！',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF1B8A5A),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '点击下方按钮将自动写入：\n${installedPortraiture.folderName}/Portraits/$portraiturePackName/\n（装完后 0 红字，进游戏对话时按 P 键即可切换该套立绘）',
                                style: const TextStyle(fontSize: 11.8, height: 1.42),
                              ),
                            ],
                          ),
                        )
                      else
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
                          child: const Text(
                            '暂未在本机 Mods 中检测到前置框架「Portraiture (#999)」。\n请先点击下方按钮前往安装 Portraiture，装好后再回来一键装入本立绘包即可！',
                            style: TextStyle(fontSize: 12.2, height: 1.45),
                          ),
                        ),
                      if (candidates.isNotEmpty) const SizedBox(height: 10),
                    ],
                    if (candidates.isEmpty && !inspection.isPortraiturePack) ...[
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
                              : '暂未在当前 Mods 目录中找到包含同名原文件的已安装模组。\n\n请先下载并安装该补丁的「前置主 MOD」，装好后再回来安装即可一键覆盖！',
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
                    ] else if (candidates.isNotEmpty) ...[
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
                                                value:
                                                    choices.contains(curTarget)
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
                                                          () =>
                                                              <String, String>{},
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
              if (inspection.isPortraiturePack &&
                  installedPortraiture == null &&
                  onOpenModDetail != null)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, 'open_portraiture'),
                  child: const Text('去装 Portraiture (#999)'),
                ),
              if (!inspection.isPortraiturePack &&
                  candidates.isEmpty &&
                  onOpenModDetail != null &&
                  rec.modId > 0)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, 'open_mod'),
                  child: const Text('回原 MOD 装前置'),
                ),
              if (!inspection.isXnbGameContentPatch)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'normal'),
                  child: const Text('仍按普通模组安装'),
                ),
              if (inspection.isPortraiturePack && installedPortraiture != null)
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'portraiture_install'),
                  icon: const Icon(Icons.portrait_rounded, size: 16),
                  label: const Text('装入 Portraiture 肖像目录'),
                ),
              if (candidates.isNotEmpty)
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'patch'),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text('一键覆盖替换'),
                )
              else if (!inspection.isPortraiturePack &&
                  !inspection.isXnbGameContentPatch &&
                  manualTargetFolder != null &&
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
    if (action == 'open_portraiture') {
      onOpenModDetail?.call(999);
      return 'cancelled';
    }
    if (action == 'portraiture_install' && installedPortraiture != null) {
      final mappings = AssetPatchService.buildPortraitureInstallMappings(
        inspection: inspection,
        packFolderName: portraiturePackName,
      );
      try {
        final written = await AssetPatchService.applyPatchFromStagingDir(
          modsDir: targetModsDir,
          stagingDir: stagingDir,
          targetModFolder: installedPortraiture.folderName,
          mappings: mappings,
          useAndroidShizuku: useAndroidShizuku,
        );
        if (written <= 0) {
          throw Exception('未成功写入立绘文件（返回码 $written）');
        }
        if (markInDownloads) {
          await settingsService.markInstalled(rec.localPath);
        }
        settingsService.notifyLocalModsMutated();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '装入成功！已将 $written 张立绘写入「${installedPortraiture.folderName}/Portraits/$portraiturePackName」，进游戏按 P 切换生效！',
            ),
          ),
        );
        return 'installed';
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text('装入 Portraiture 失败：$e')));
        return 'cancelled';
      }
    }
    if (action == 'open_mod') {
      if (onOpenModDetail != null && rec.modId > 0) {
        onOpenModDetail(rec.modId);
      }
      return 'cancelled';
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
        if (markInDownloads) {
          await settingsService.markInstalled(rec.localPath);
        }
        settingsService.notifyLocalModsMutated();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '覆盖成功！已将 $replaced 个文件写入「$manualTargetFolder」，本地模组状态已同步刷新。',
            ),
          ),
        );
        return 'installed';
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text('补丁覆盖失败：$e')));
        return 'cancelled';
      }
    }
    if (action != 'patch' || candidates.isEmpty) return 'cancelled';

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
      if (markInDownloads) {
        await settingsService.markInstalled(rec.localPath);
      }
      settingsService.notifyLocalModsMutated();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '覆盖成功！已将 $replaced 个补丁文件精准替换到「${chosen.modDisplayName}」，进游戏即生效。',
          ),
        ),
      );
      return 'installed';
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('补丁覆盖失败：$e')));
      return 'cancelled';
    }
  }

  /// 同 UniqueID 覆盖式汉化/更新包检测与原目录合并弹窗
  /// 返回值：`'installed'` | `'cancelled'` | `'fallback_normal'`
  static Future<String> _tryHandleSameUniqueIdOverlayInstall({
    required BuildContext context,
    required DownloadedModRecord rec,
    required Directory stagingDir,
    required String targetModsDir,
    required bool useAndroidShizuku,
    required bool canAccessModsDir,
    required SettingsService settingsService,
    required bool markInDownloads,
  }) async {
    if (!canAccessModsDir || targetModsDir.trim().isEmpty) {
      return 'fallback_normal';
    }
    final packages =
        await AssetPatchService.inspectStagingModPackages(stagingDir);
    if (packages.isEmpty || !context.mounted) {
      return 'fallback_normal';
    }

    final scan = await InstalledModMatcher.scanLocalMods(settingsService);
    if (scan.mods.isEmpty || !context.mounted) {
      return 'fallback_normal';
    }

    final localByUid = <String, InstalledModSnapshot>{};
    for (final m in scan.mods) {
      final uid = m.uniqueId.trim().toLowerCase();
      if (uid.isNotEmpty) localByUid[uid] = m;
      for (final subUid in m.probe.allUniqueIds) {
        final lower = subUid.trim().toLowerCase();
        if (lower.isNotEmpty) localByUid.putIfAbsent(lower, () => m);
      }
    }

    final matchedPairs = <({
      StagingModPackage pkg,
      InstalledModSnapshot target,
      String targetSubdir,
    })>[];
    for (final pkg in packages) {
      final uid = pkg.uniqueId.trim().toLowerCase();
      if (uid.isEmpty) continue;
      final existing = localByUid[uid];
      if (existing != null) {
        matchedPairs.add((
          pkg: pkg,
          target: existing,
          targetSubdir: existing.probe.subdirForUniqueId(pkg.uniqueId),
        ));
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
                    final previewFiles =
                        pair.pkg.fileRelPaths.take(4).join('、');
                    final extra = pair.pkg.fileRelPaths.length > 4
                        ? ' 等 ${pair.pkg.fileRelPaths.length} 个文件'
                        : '（共 ${pair.pkg.fileRelPaths.length} 个文件）';
                    final targetDirLabel = pair.targetSubdir.isEmpty
                        ? pair.target.folderName
                        : '${pair.target.folderName}/${pair.targetSubdir}';
                    final verHint = pair.pkg.version.isNotEmpty &&
                            pair.target.version.isNotEmpty &&
                            pair.target.version != '-'
                        ? '（v${pair.target.version} → v${pair.pkg.version}）'
                        : '';
                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1B8A5A).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color:
                              const Color(0xFF1B8A5A).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '目标 MOD：${pair.target.name}$verHint',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '覆盖到目录：$targetDirLabel',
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
    if (action != 'merge') return 'cancelled';

    try {
      int totalWritten = 0;
      final matchedUids = <String>{};
      final isRecTranslation = RegExp(
        r'(chinese|中文|汉化|漢化|\bchs\b|\bcht\b|\bcn\b)',
        caseSensitive: false,
      ).hasMatch('${rec.modName} ${rec.fileName}');
      for (final pair in matchedPairs) {
        matchedUids.add(pair.pkg.uniqueId.trim().toLowerCase());
        // 若正在合并覆盖的是旧版汉化包（版本号低于已安装主 MOD），自动保留主 MOD 的 manifest.json，防止覆盖汉化导致版本号倒退触发假更新
        final preserveNewerManifest =
            (pair.pkg.hasChineseFiles || isRecTranslation) &&
                pair.target.version.isNotEmpty &&
                pair.pkg.version.isNotEmpty &&
                LocalModHealthService.isRemoteVersionNewer(
                  pair.target.version,
                  pair.pkg.version,
                );
        totalWritten += await AssetPatchService.mergeModPackageIntoExisting(
          modsDir: targetModsDir,
          stagingDir: stagingDir,
          pkg: pair.pkg,
          targetModFolder: pair.target.folderName,
          targetSubdir: pair.targetSubdir,
          preserveManifest: preserveNewerManifest,
          useAndroidShizuku: useAndroidShizuku,
        );
      }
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
      if (markInDownloads) {
        await settingsService.markInstalled(rec.localPath);
      }
      settingsService.notifyLocalModsMutated();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '覆盖成功！已合并写入 $totalWritten 个文件到原 MOD 目录，本地模组状态已自动刷新。',
          ),
        ),
      );
      return 'installed';
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('合并覆盖失败：$e')));
      return 'cancelled';
    }
  }

  /// 装入游戏前自动检索本地已装 MOD 冲突
  static Future<bool> _confirmInstallIfConflict(
    BuildContext context,
    DownloadedModRecord rec,
    SettingsService settingsService,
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
}
