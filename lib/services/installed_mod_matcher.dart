import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/mod_models.dart';
import 'android_storage_service.dart';
import 'local_mod_health_service.dart';
import 'mod_localization_service.dart';
import 'settings_service.dart';

/// 本地已安装模组的精简快照（用于前置依赖、冲突与本地汉化体检精准比对）
class InstalledModSnapshot {
  const InstalledModSnapshot({
    required this.folderName,
    required this.name,
    required this.version,
    required this.nexusId,
    required this.enabled,
    this.uniqueId = '',
    this.probe = const LocalModI18nProbe(),
  });

  final String folderName;
  final String name;
  final String version;
  final int nexusId;
  final bool enabled;
  final String uniqueId;
  final LocalModI18nProbe probe;
}

/// 前置依赖的本地安装状态
enum RequirementInstallState {
  installed('已安装'),
  installedDisabled('已装(已禁用)'),
  smapiReady('已安装(启动器)'),
  downloadedPendingInstall('已下载·待装入'),
  notInstalled('未安装');

  const RequirementInstallState(this.label);
  final String label;

  bool get isInstalled =>
      this == installed || this == installedDisabled || this == smapiReady;
}

/// 单个前置依赖的匹配结果
class RequirementMatchResult {
  const RequirementMatchResult({
    required this.state,
    this.installedVersion,
    this.sourceHint,
  });

  final RequirementInstallState state;
  final String? installedVersion;
  final String? sourceHint;
}

/// 本地 Mods 扫描结果包
class LocalInstalledScanResult {
  const LocalInstalledScanResult({
    required this.mods,
    required this.smapiDetected,
    required this.scannedDirectory,
  });

  final List<InstalledModSnapshot> mods;
  final bool smapiDetected;
  final bool scannedDirectory;
}

/// 本地已安装模组与前置依赖精准匹配工具
class InstalledModMatcher {
  /// 扫描当前设备绑定的星露谷 Mods 目录（Android 走 Shizuku，Windows 读本地目录）
  static Future<LocalInstalledScanResult> scanLocalMods(
    SettingsService settingsService,
  ) async {
    final savedDir = settingsService.settings.gameModsDir.trim();

    if (Platform.isAndroid) {
      final status = await AndroidStorageService.getShizukuStatus();
      if (status == ShizukuStatus.ready) {
        try {
          final targetDir = (savedDir.isNotEmpty &&
                  !savedDir.startsWith('content://') &&
                  !savedDir.endsWith('abc.smapi.gameloader/files/mods'))
              ? savedDir
              : AndroidStorageService.smapiDefaultModsDir;
          final rawList =
              await AndroidStorageService.shizukuListMods(modsDir: targetDir);
          final found = rawList
              .map(
                (m) => InstalledModSnapshot(
                  folderName: (m['folderName'] ?? '').toString(),
                  name: (m['name'] ?? '').toString(),
                  version: (m['version'] ?? '').toString(),
                  nexusId: int.tryParse(m['nexusId']?.toString() ?? '') ?? 0,
                  enabled: m['enabled'] == true,
                  uniqueId: (m['uniqueId'] ?? '').toString(),
                  probe: LocalModI18nProbe.fromMap(m),
                ),
              )
              .toList();
          return LocalInstalledScanResult(
            mods: found,
            smapiDetected: true,
            scannedDirectory: true,
          );
        } catch (_) {
          // 回退到下面只靠下载记录
        }
      }
      if (savedDir.isNotEmpty &&
          !savedDir.contains('Android/data') &&
          !savedDir.startsWith('content://')) {
        return _scanDirectory(savedDir);
      }
      final hasAnyInstalled =
          settingsService.downloads.any((d) => d.installed);
      return LocalInstalledScanResult(
        mods: const [],
        smapiDetected: hasAnyInstalled,
        scannedDirectory: false,
      );
    }

    if (savedDir.isNotEmpty) {
      return _scanDirectory(savedDir);
    }
    return LocalInstalledScanResult(
      mods: const [],
      smapiDetected: settingsService.downloads.any((d) => d.installed),
      scannedDirectory: false,
    );
  }

  static Future<LocalInstalledScanResult> _scanDirectory(String modsDir) async {
    final root = Directory(modsDir);
    if (!await root.exists()) {
      return const LocalInstalledScanResult(
        mods: [],
        smapiDetected: false,
        scannedDirectory: false,
      );
    }
    final found = <InstalledModSnapshot>[];
    try {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final folderName = p.basename(entity.path);
        if (folderName.startsWith('.stardewnw_deleted_') ||
            folderName.startsWith('.stardewnw_staging_') ||
            folderName == '.stardewnw_trash') {
          continue;
        }
        final enabled = !folderName.startsWith('.');
        final manifest = await _readManifestRecursive(entity, depth: 0);
        final probe = await ModLocalizationService.probeLocalDirectory(entity);
        dynamic readRawCi(String key) {
          if (manifest == null) return null;
          if (manifest.containsKey(key)) return manifest[key];
          final kl = key.toLowerCase();
          for (final entry in manifest.entries) {
            if (entry.key.toLowerCase() == kl) return entry.value;
          }
          return null;
        }

        final mName = readRawCi('Name')?.toString().trim();
        final rawVer = LocalModHealthService.normalizeManifestVersion(
          readRawCi('Version'),
        );
        final mUid = readRawCi('UniqueID')?.toString().trim();
        found.add(
          InstalledModSnapshot(
            folderName: folderName,
            name: (mName != null && mName.isNotEmpty)
                ? mName
                : (enabled ? folderName : folderName.substring(1)),
            version: rawVer == '-' ? '' : rawVer,
            nexusId: _extractNexusId(manifest),
            enabled: enabled,
            uniqueId: mUid ?? '',
            probe: probe,
          ),
        );
      }
    } catch (_) {}

    // 检测上级目录是否存在 SMAPI 主程序（或目录内已有模组）
    final parentDir = p.dirname(modsDir);
    final smapiExe = File(p.join(parentDir, 'StardewModdingAPI.exe'));
    final smapiReady = await smapiExe.exists() || found.isNotEmpty;

    return LocalInstalledScanResult(
      mods: found,
      smapiDetected: smapiReady,
      scannedDirectory: true,
    );
  }

  /// 精准匹配单条前置依赖是否在本地已安装或已下载待装入
  static RequirementMatchResult matchRequirement({
    required ModRequirement req,
    required LocalInstalledScanResult localScan,
    required Set<int> installedDownloadModIds,
    Set<int> downloadedPendingModIds = const {},
  }) {
    final normReq = _normalize(req.modName);

    // 1. 特殊识别 SMAPI 主框架（Nexus #2400 或名称含 SMAPI - Stardew Modding API）
    final isSmapi = req.modId == 2400 ||
        normReq == 'smapi' ||
        normReq.startsWith('smapistardewmoddingapi');
    if (isSmapi && localScan.smapiDetected) {
      return const RequirementMatchResult(
        state: RequirementInstallState.smapiReady,
        sourceHint: 'SMAPI 启动器已就绪，无需重复装进 Mods',
      );
    }

    // 2. 第一优先级：按精确 Nexus Mod ID 匹配（100% 准确）
    if (req.modId != null && req.modId! > 0) {
      for (final local in localScan.mods) {
        if (local.nexusId == req.modId) {
          return RequirementMatchResult(
            state: local.enabled
                ? RequirementInstallState.installed
                : RequirementInstallState.installedDisabled,
            installedVersion:
                local.version.isNotEmpty && local.version != '-'
                    ? local.version
                    : null,
            sourceHint: local.enabled ? '已在本地 Mods 目录中' : '已在本地但当前已禁用，可去本地模组开启',
          );
        }
      }
    }

    // 3. 第二优先级：按归一化模组名 / 文件夹名匹配（自动去除括号简称如 (GMCM) 和空格）
    if (normReq.length >= 3) {
      for (final local in localScan.mods) {
        final normLocalName = _normalize(local.name);
        final normFolder = _normalize(local.folderName);
        final matched = (normLocalName.isNotEmpty &&
                (normLocalName == normReq ||
                    (normLocalName.length >= 6 &&
                        (normReq.contains(normLocalName) ||
                            normLocalName.contains(normReq))))) ||
            (normFolder.isNotEmpty && normFolder == normReq);
        if (matched) {
          return RequirementMatchResult(
            state: local.enabled
                ? RequirementInstallState.installed
                : RequirementInstallState.installedDisabled,
            installedVersion:
                local.version.isNotEmpty && local.version != '-'
                    ? local.version
                    : null,
            sourceHint: local.enabled ? '已在本地 Mods 目录中' : '已在本地但当前已禁用，可去本地模组开启',
          );
        }
      }
    }

    // 4. 第三优先级：结合「下载管理」记录（已安装 / 已下载待装入）
    // 注：若已实锤扫描本地目录且目录已完全清空，绝不把旧下载记录谎报成「已安装」，而是提示为待装入或未安装
    if (req.modId != null && req.modId! > 0) {
      final diskConfirmedEmpty =
          localScan.scannedDirectory && localScan.mods.isEmpty;
      if (!diskConfirmedEmpty && installedDownloadModIds.contains(req.modId)) {
        return const RequirementMatchResult(
          state: RequirementInstallState.installed,
          sourceHint: '已通过星露谷NW下载并安装',
        );
      }
      if (downloadedPendingModIds.contains(req.modId) ||
          (diskConfirmedEmpty && installedDownloadModIds.contains(req.modId))) {
        return const RequirementMatchResult(
          state: RequirementInstallState.downloadedPendingInstall,
          sourceHint: '压缩包已下载完成，点右侧前往下载管理一键装入游戏',
        );
      }
    }

    return const RequirementMatchResult(
      state: RequirementInstallState.notInstalled,
    );
  }

  static String _normalize(String raw) {
    final noParens = raw.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    return noParens
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
  }

  static Future<Map<String, dynamic>?> _readManifestRecursive(
    Directory dir, {
    required int depth,
  }) async {
    final direct = File(p.join(dir.path, 'manifest.json'));
    if (await direct.exists()) return _parseManifest(direct);
    if (depth >= 1) return null;
    try {
      await for (final child in dir.list(followLinks: false)) {
        if (child is Directory) {
          final nested = await _readManifestRecursive(child, depth: depth + 1);
          if (nested != null) return nested;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<Map<String, dynamic>?> _parseManifest(File file) async {
    try {
      var raw = await file.readAsString();
      if (raw.startsWith('\uFEFF')) raw = raw.substring(1);
      raw = raw.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
      raw = raw.replaceAllMapped(RegExp(r',(\s*[}\]])'), (m) => m.group(1)!);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  static int _extractNexusId(Map<String, dynamic>? manifest) {
    if (manifest == null) return 0;
    dynamic keys = manifest['UpdateKeys'];
    if (keys == null) {
      for (final e in manifest.entries) {
        if (e.key.toLowerCase() == 'updatekeys') {
          keys = e.value;
          break;
        }
      }
    }
    if (keys is! List) return 0;
    final reg = RegExp(r'nexus\s*:\s*(\d+)', caseSensitive: false);
    for (final k in keys) {
      final m = reg.firstMatch(k.toString());
      if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    }
    return 0;
  }
}
