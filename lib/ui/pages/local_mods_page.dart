import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import '../../models/mod_models.dart';
import '../../services/android_storage_service.dart';
import '../../services/download_manager_service.dart';
import '../../services/local_mod_catalog_service.dart';
import '../../services/local_mod_health_service.dart';
import '../../services/local_mod_patcher_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/mod_localization_service.dart';
import '../../services/mod_share_list_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import '../theme/stardew_theme.dart';
import '../widgets/local_mods_tools_sheets.dart';
import '../widgets/mod_archive_install_helper.dart';
import 'mod_config_center_page.dart';
import 'mod_detail_page.dart';

/// 本地已安装模组条目模型（含从 manifest.json UpdateKeys 提取的精确 Nexus Mod ID 与本地汉化探针）
class LocalInstalledMod {
  const LocalInstalledMod({
    required this.dirPath,
    required this.folderName,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.uniqueId,
    required this.nexusId,
    required this.enabled,
    this.probe = const LocalModI18nProbe(),
  });

  final String dirPath;
  final String folderName;
  final String name;
  final String version;
  final String author;
  final String description;
  final String uniqueId;
  final int nexusId;
  final bool enabled;
  final LocalModI18nProbe probe;
}

/// 本地模组管理页（支持自动中文翻译、中文搜索、一键跳回原 MOD 详情页、启停、卸载与一键清空）
class LocalModsPage extends StatefulWidget {
  const LocalModsPage({
    super.key,
    required this.settingsService,
    required this.installerService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.downloadManager,
  });

  final SettingsService settingsService;
  final ModInstallerService installerService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final DownloadManagerService downloadManager;

  @override
  State<LocalModsPage> createState() => _LocalModsPageState();
}

class _LocalModsPageState extends State<LocalModsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<LocalInstalledMod> _mods = [];
  final Map<String, String> _zhNames = {};
  final Map<String, String> _zhDescs = {};
  Map<String, LocalModAuditResult> _auditResults = {};
  Map<String, String> _modCategoryGroups = {};
  Map<String, int> _resolvedNexusIds = {};
  Map<String, LocalModUpdateInfo> _availableUpdates = {};
  Map<String, ModDependencyAuditEntry> _missingDepEntries = {};
  final Set<String> _resolvingJump = {};
  bool _scanning = false;
  bool _checkingUpdates = false;
  bool _pendingRefresh = false;
  int _suppressSettingsRefreshDepth = 0;
  int _scanEpoch = 0;
  String? _scanError;
  int _filterState = 0; // 0: 全部, 1: 已启用, 2: 已禁用, 3: 缺汉化, 4: 可更新, 5: 缺前置
  String _selectedCategoryGroupId = 'all';
  ShizukuStatus _shizukuStatus = ShizukuStatus.unsupported;

  @override
  void initState() {
    super.initState();
    widget.settingsService.addListener(_onSettingsChanged);
    _refreshAll();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    widget.settingsService.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (_suppressSettingsRefreshDepth > 0) return;
    if (mounted) _refreshAll();
  }

  Future<void> _runWithoutSelfRefresh(Future<void> Function() action) async {
    _suppressSettingsRefreshDepth++;
    try {
      await action();
    } finally {
      _suppressSettingsRefreshDepth--;
    }
  }

  String get _effectiveAndroidModsDir {
    final saved = widget.settingsService.settings.gameModsDir.trim();
    if (saved.isNotEmpty && !saved.startsWith('content://')) {
      if (saved.endsWith('abc.smapi.gameloader/files/mods')) {
        return AndroidStorageService.smapiDefaultModsDir;
      }
      return saved;
    }
    return AndroidStorageService.smapiDefaultModsDir;
  }

  /// 检测环境权限/Shizuku 状态并自动扫描已安装模组（支持并发重入自动补扫，绝不吞掉刚安装完的最新状态）
  Future<void> _refreshAll() async {
    if (_scanning) {
      _pendingRefresh = true;
      return;
    }
    try {
      await _performRefreshAll();
    } finally {
      if (_pendingRefresh && mounted) {
        _pendingRefresh = false;
        _refreshAll();
      }
    }
  }

  Future<void> _performRefreshAll() async {
    if (Platform.isAndroid) {
      final st = await AndroidStorageService.getShizukuStatus();
      if (mounted) setState(() => _shizukuStatus = st);
      if (st == ShizukuStatus.ready) {
        await _scanViaShizuku();
        return;
      }
      final saved = widget.settingsService.settings.gameModsDir.trim();
      if (saved.isNotEmpty &&
          !saved.contains('Android/data') &&
          !saved.startsWith('content://')) {
        await _scanNormalDirectory(saved);
        return;
      }
      if (mounted) {
        setState(() {
          _mods = [];
          _scanError = null;
          _scanning = false;
        });
      }
      return;
    }

    final winDir = widget.settingsService.settings.gameModsDir.trim();
    if (winDir.isEmpty) {
      setState(() {
        _mods = [];
        _scanError = null;
      });
      return;
    }
    await _scanNormalDirectory(winDir);
  }

  /// Android Shizuku 通道扫描 SMAPI Mods 目录
  Future<void> _scanViaShizuku() async {
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final targetDir = _effectiveAndroidModsDir;
      final rawList =
          await AndroidStorageService.shizukuListMods(modsDir: targetDir);
      final found = rawList
          .map(
            (m) => LocalInstalledMod(
              dirPath: (m['dirPath'] ?? '').toString(),
              folderName: (m['folderName'] ?? '').toString(),
              name: (m['name'] ?? '').toString(),
              version: (m['version'] ?? '-').toString(),
              author: (m['author'] ?? '未知作者').toString(),
              description: (m['description'] ?? '').toString(),
              uniqueId: (m['uniqueId'] ?? '').toString(),
              nexusId: int.tryParse(m['nexusId']?.toString() ?? '') ?? 0,
              enabled: m['enabled'] == true,
              probe: LocalModI18nProbe.fromMap(m),
            ),
          )
          .toList();
      _applyScannedMods(found);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _mods = [];
        _scanError = 'Shizuku 扫描失败：$e';
        _scanning = false;
      });
    }
  }

  /// 普通目录扫描（Windows 端与非受限安卓目录）
  Future<void> _scanNormalDirectory(String modsDir) async {
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final root = Directory(modsDir);
      if (!await root.exists()) {
        setState(() {
          _mods = [];
          _scanError = '绑定的目录不存在：\n$modsDir';
          _scanning = false;
        });
        return;
      }
      final found = <LocalInstalledMod>[];
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final folderName = p.basename(entity.path);
        if (folderName.startsWith('.stardewnw_deleted_') ||
            folderName.startsWith('.stardewnw_staging_') ||
            folderName == '.stardewnw_trash') {
          continue;
        }
        final isEnabled = !folderName.startsWith('.');
        final manifest = await _readManifestRecursive(entity, depth: 0);
        final probe = await ModLocalizationService.probeLocalDirectory(entity);
        dynamic readManifestRaw(String key) {
          if (manifest == null) return null;
          if (manifest.containsKey(key)) return manifest[key];
          final kl = key.toLowerCase();
          for (final entry in manifest.entries) {
            if (entry.key.toLowerCase() == kl) return entry.value;
          }
          return null;
        }

        final mName = readManifestRaw('Name')?.toString().trim();
        final mVer =
            LocalModHealthService.normalizeManifestVersion(readManifestRaw('Version'));
        final mAuthor = readManifestRaw('Author')?.toString().trim();
        final mDesc = readManifestRaw('Description')?.toString().trim();
        final mUid = readManifestRaw('UniqueID')?.toString().trim();
        found.add(
          LocalInstalledMod(
            dirPath: entity.path,
            folderName: folderName,
            name: (mName != null && mName.isNotEmpty)
                ? mName
                : (isEnabled ? folderName : folderName.substring(1)),
            version: mVer,
            author:
                (mAuthor != null && mAuthor.isNotEmpty) ? mAuthor : '未知作者',
            description: mDesc ?? '',
            uniqueId: mUid ?? '',
            nexusId: _extractNexusId(manifest),
            enabled: isEnabled,
            probe: probe,
          ),
        );
      }
      _applyScannedMods(found);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _mods = [];
        _scanError = '无法读取该目录：\n$e';
        _scanning = false;
      });
    }
  }

  Map<String, LocalModAuditResult> _computeAuditResults(
    List<LocalInstalledMod> list,
  ) {
    return ModLocalizationService.auditInstalledMods(
      list
          .map(
            (m) => (
              key: m.folderName,
              name: m.name,
              folderName: m.folderName,
              nexusId: m.nexusId,
              enabled: m.enabled,
              probe: m.probe,
              uniqueId: m.uniqueId,
            ),
          )
          .toList(),
      zhNamesByKey: _zhNames,
    );
  }

  LocalModMeta _toModMeta(LocalInstalledMod m) => LocalModMeta(
        folderName: m.folderName,
        name: m.name,
        author: m.author,
        description: m.description,
        uniqueId: m.uniqueId,
        nexusId: m.nexusId,
        hasDll: m.probe.hasDll,
        dependencyUniqueIds: m.probe.dependencyUniqueIds,
      );

  /// 零网络同步计算全部本地模组的关联 Nexus ID 与大厅同款大类归属
  ({Map<String, int> resolvedIds, Map<String, String> categoryGroups})
      _computeLocalCatalog(List<LocalInstalledMod> list) {
    final metas = list.map(_toModMeta).toList();
    final downloads = widget.settingsService.downloads;
    final history = widget.settingsService.browsingHistory;
    final favorites = widget.settingsService.favoriteItems;

    final resolvedIds = <String, int>{};
    final categoryGroups = <String, String>{};

    for (int i = 0; i < list.length; i++) {
      final mod = list[i];
      final meta = metas[i];
      final cachedResolved = _resolvedNexusIds[mod.folderName] ?? 0;
      final resolvedId = mod.nexusId > 0
          ? mod.nexusId
          : (cachedResolved > 0
              ? cachedResolved
              : LocalModCatalogService.resolveLocalNexusId(
                  target: meta,
                  allLocalMods: metas,
                  downloads: downloads,
                  browsingHistory: history,
                  favoriteItems: favorites,
                  zhName: _zhNames[mod.folderName],
                ));
      if (resolvedId > 0) {
        resolvedIds[mod.folderName] = resolvedId;
      }
      final rawCat = resolvedId > 0
          ? widget.settingsService.getCachedModCategory(resolvedId)
          : null;
      categoryGroups[mod.folderName] =
          LocalModCatalogService.classifyCategoryGroupId(
        mod: meta,
        rawNexusCategory: rawCat,
      );
    }
    return (resolvedIds: resolvedIds, categoryGroups: categoryGroups);
  }

  /// 后台静默批量补全未缓存的官方 N 网分类，补回后自动无缝校正大厅分类归属
  Future<void> _backfillRemoteModCategories(
    List<LocalInstalledMod> list,
    Map<String, int> resolvedIds,
  ) async {
    final missingIds = <int>{};
    for (final mod in list) {
      final id = mod.nexusId > 0
          ? mod.nexusId
          : (resolvedIds[mod.folderName] ?? 0);
      if (id > 0 && widget.settingsService.getCachedModCategory(id) == null) {
        missingIds.add(id);
      }
    }
    if (missingIds.isEmpty) return;

    final fetched =
        await widget.apiService.fetchModCategoriesByIds(missingIds.toList());
    if (fetched.isEmpty || !mounted) return;

    await widget.settingsService.cacheModCategories(fetched);
    if (!mounted || _mods.isEmpty) return;
    final updated = _computeLocalCatalog(_mods);
    setState(() {
      _resolvedNexusIds = updated.resolvedIds;
      _modCategoryGroups = updated.categoryGroups;
    });
  }

  List<LocalModHealthInput> _buildHealthInputs(
    List<LocalInstalledMod> list, {
    Map<String, int>? resolvedOverride,
    Map<String, LocalModAuditResult>? auditOverride,
  }) {
    final resMap = resolvedOverride ?? _resolvedNexusIds;
    final audits = auditOverride ?? _auditResults;
    return list
        .map(
          (m) {
            final isUnkeyedTranslationPack = m.nexusId <= 0 &&
                audits[m.folderName]?.status ==
                    LocalChineseStatus.isTranslationPackSelf;
            return LocalModHealthInput(
              folderName: m.folderName,
              name: m.name,
              version: m.version,
              uniqueId: m.uniqueId,
              effectiveNexusId: m.nexusId > 0
                  ? m.nexusId
                  : (isUnkeyedTranslationPack ? 0 : (resMap[m.folderName] ?? 0)),
              manifestNexusId: m.nexusId,
              updateKeys: m.probe.updateKeys,
              enabled: m.enabled,
              allUniqueIds: m.probe.allUniqueIds,
              requiredDependencyUniqueIds: m.probe.requiredDependencyUniqueIds,
            );
          },
        )
        .toList();
  }

  void _applyScannedMods(
    List<LocalInstalledMod> found, {
    bool triggerBackgroundJobs = true,
  }) {
    final epoch = ++_scanEpoch;
    found.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    // 1. 立即清理已卸载/已改名模组在所有缓存字典中的残留 key，杜绝任何页面或子筛选残留幽灵条目
    final byFolder = {for (final m in found) m.folderName: m};
    final folderSet = byFolder.keys.toSet();
    _zhNames.removeWhere((k, _) => !folderSet.contains(k));
    _zhDescs.removeWhere((k, _) => !folderSet.contains(k));
    _resolvingJump.removeWhere((k) => !folderSet.contains(k));

    // 2. 全量同步重算「缺汉化 / 分类 / 缺前置 / 可更新」全部派生状态
    final auditMap = _computeAuditResults(found);
    final catalog = _computeLocalCatalog(found);
    final depAudit = LocalModHealthService.auditMissingDependencies(
      _buildHealthInputs(
        found,
        resolvedOverride: catalog.resolvedIds,
        auditOverride: auditMap,
      ),
    );
    final keptUpdates = <String, LocalModUpdateInfo>{};
    _availableUpdates.forEach((folder, info) {
      final mod = byFolder[folder];
      if (mod == null || !mod.enabled) return;
      if (!LocalModHealthService.isRemoteVersionNewer(
        info.remoteVersion,
        mod.version,
      )) {
        return;
      }
      keptUpdates[folder] = LocalModUpdateInfo(
        folderName: info.folderName,
        nexusId: info.nexusId,
        localVersion: mod.version,
        remoteVersion: info.remoteVersion,
        remoteName: info.remoteName,
        remoteUpdatedAt: info.remoteUpdatedAt,
      );
    });

    // 3. 筛选器防空悬回正：卸载/禁用导致当前选中的状态或分类归 0 时自动退回安全视图
    int nextFilter = _filterState;
    if (nextFilter == 4 && keptUpdates.isEmpty) {
      nextFilter = 0;
    } else if (nextFilter == 5 && depAudit.isEmpty) {
      nextFilter = 0;
    } else if (nextFilter == 2 && !found.any((m) => !m.enabled)) {
      nextFilter = 0;
    } else if (nextFilter == 3 &&
        !found.any(
          (m) =>
              m.enabled &&
              auditMap[m.folderName]?.status ==
                  LocalChineseStatus.missingChinese,
        )) {
      nextFilter = 0;
    }

    String nextCategory = _selectedCategoryGroupId;
    if (nextCategory != 'all') {
      final stillHasCat = found.any((m) {
        if (nextFilter == 1 && !m.enabled) return false;
        if (nextFilter == 2 && m.enabled) return false;
        if (nextFilter == 3 &&
            (!m.enabled ||
                auditMap[m.folderName]?.status !=
                    LocalChineseStatus.missingChinese)) {
          return false;
        }
        if (nextFilter == 4 && !keptUpdates.containsKey(m.folderName)) {
          return false;
        }
        if (nextFilter == 5 && !depAudit.containsKey(m.folderName)) {
          return false;
        }
        return (catalog.categoryGroups[m.folderName] ?? 'misc') == nextCategory;
      });
      if (!stillHasCat) {
        nextCategory = 'all';
      }
    }

    if (!mounted) return;
    setState(() {
      _mods = found;
      _auditResults = auditMap;
      _resolvedNexusIds = catalog.resolvedIds;
      _modCategoryGroups = catalog.categoryGroups;
      _missingDepEntries = depAudit;
      _availableUpdates = keptUpdates;
      _filterState = nextFilter;
      _selectedCategoryGroupId = nextCategory;
      _scanning = false;
    });
    if (triggerBackgroundJobs) {
      _backfillRemoteModCategories(found, catalog.resolvedIds);
      if (widget.settingsService.settings.autoTranslate) {
        _translateInstalledMods(found, epoch);
      }
    }
  }

  /// 后台并发将本地英文模组名与简介自动翻译为中文（带代际防竞态保护，绝不把已卸载模组写回缓存）
  Future<void> _translateInstalledMods(
    List<LocalInstalledMod> list,
    int epoch,
  ) async {
    for (final mod in list) {
      if (epoch != _scanEpoch) return;
      final cachedName = widget.translationService.getCached(mod.name);
      if (cachedName != null && cachedName.isNotEmpty) {
        _zhNames[mod.folderName] = cachedName;
      }
      if (mod.description.isNotEmpty) {
        final cachedDesc = widget.translationService.getCached(mod.description);
        if (cachedDesc != null && cachedDesc.isNotEmpty) {
          _zhDescs[mod.folderName] = cachedDesc;
        }
      }
    }
    if (mounted && epoch == _scanEpoch) {
      setState(() {
        _auditResults = _computeAuditResults(_mods);
      });
    }

    // 批量并发翻译尚未缓存的本地模组
    await Future.wait(
      list.map((mod) async {
        if (epoch != _scanEpoch) return;
        if (!_zhNames.containsKey(mod.folderName) && mod.name.isNotEmpty) {
          final zh = await widget.translationService.translateToZh(mod.name);
          if (mounted && epoch == _scanEpoch && zh.isNotEmpty) {
            setState(() => _zhNames[mod.folderName] = zh);
          }
        }
        if (epoch != _scanEpoch) return;
        if (!_zhDescs.containsKey(mod.folderName) &&
            mod.description.isNotEmpty) {
          final zhD =
              await widget.translationService.translateToZh(mod.description);
          if (mounted && epoch == _scanEpoch && zhD.isNotEmpty) {
            setState(() => _zhDescs[mod.folderName] = zhD);
          }
        }
      }),
    );
    // 中文译名齐备后二次精算本地汉化体检与分类归属（方便用中文名交叉识别纯中文独立汉化包与浏览历史）
    if (mounted && epoch == _scanEpoch && _mods.isNotEmpty) {
      final catalog = _computeLocalCatalog(_mods);
      setState(() {
        _auditResults = _computeAuditResults(_mods);
        _resolvedNexusIds = catalog.resolvedIds;
        _modCategoryGroups = catalog.categoryGroups;
      });
    }
  }

  /// 从 manifest.json 的 UpdateKeys 中提取精确的 Nexus Mod 编号（如 ["Nexus:239"] -> 239，大小写不敏感）
  int _extractNexusId(Map<String, dynamic>? manifest) {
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
      if (m != null) {
        return int.tryParse(m.group(1)!) ?? 0;
      }
    }
    return 0;
  }

  /// 一键检查全部本地模组是否有真实新版本（SMAPI 官方权威接口 + N 网批量版本 + 真实在架文件列表三重精准防误报校验）
  Future<void> _checkAllModUpdates() async {
    if (_checkingUpdates || _mods.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final inputs = _buildHealthInputs(_mods);
    // 仅将 manifest.json 中明确声明 UpdateKeys 的精确 Nexus ID 交给 N 网查版本，杜绝模糊猜 ID 带来的可选包/子包假更新
    final checkableNexusIds = inputs
        .map((e) => e.authoritativeNexusId)
        .where((id) => id > 0)
        .toSet()
        .toList();
    final hasAnyUid = inputs.any((e) => e.uniqueId.trim().isNotEmpty);
    if (checkableNexusIds.isEmpty && !hasAnyUid) {
      messenger.showSnackBar(
        const SnackBar(content: Text('当前本地模组均未携带 UpdateKeys 或 UniqueID，无法查更新。')),
      );
      return;
    }

    setState(() => _checkingUpdates = true);
    try {
      // 阶段 1：并发请求 SMAPI 官方权威更新检测接口 + N 网官方批量接口
      final smapiFuture = widget.apiService.fetchSmapiOfficialUpdates(inputs);
      final nexusFuture = checkableNexusIds.isNotEmpty
          ? widget.apiService.fetchModVersionsByIds(checkableNexusIds)
          : Future.value(
              const <int,
                  ({
                    int modId,
                    String name,
                    String version,
                    String categoryName,
                    DateTime? updatedAt,
                  })>{},
            );

      final smapiOfficial = await smapiFuture;
      Map<
          int,
          ({
            int modId,
            String name,
            String version,
            String categoryName,
            DateTime? updatedAt,
          })> briefs = const {};
      Object? nexusError;
      try {
        briefs = await nexusFuture;
      } catch (e) {
        nexusError = e;
      }
      if (!mounted) return;
      if (briefs.isEmpty && smapiOfficial.isEmpty && nexusError != null) {
        throw nexusError;
      }

      // 顺便把拉回的官方分类写入缓存，进一步提升本地分类准确度
      final catMap = <int, String>{};
      briefs.forEach((id, info) {
        if (info.categoryName.isNotEmpty) catMap[id] = info.categoryName;
      });
      if (catMap.isNotEmpty) {
        await widget.settingsService.cacheModCategories(catMap);
      }

      // 阶段 2：综合 SMAPI 官方结论 + 同 Nexus ID 兄弟包/可选补丁消歧计算候选可更新列表
      final candidateUpdates = LocalModHealthService.computeAvailableUpdates(
        localMods: inputs,
        remoteBriefs: briefs,
        smapiOfficialResults: smapiOfficial,
      );

      // 阶段 3：对少量疑似可更新的候选，二次核验 N 网真实在架文件列表（modFiles），
      // 彻底剔除「网页标称版本 != 主文件版本」和「手机版/可选补丁早已是该分支最新」的假警报
      Map<String, LocalModUpdateInfo> updates = candidateUpdates;
      if (candidateUpdates.isNotEmpty) {
        final candNexusIds = candidateUpdates.values
            .map((e) => e.nexusId)
            .where((id) => id > 0)
            .toSet()
            .toList();
        final filesByModId = <int, List<ModFile>>{};
        // 每次最多并发 6 个，避免触发 N 网限流
        for (int i = 0; i < candNexusIds.length; i += 6) {
          final slice = candNexusIds.sublist(
            i,
            (i + 6) > candNexusIds.length ? candNexusIds.length : i + 6,
          );
          await Future.wait(
            slice.map((nid) async {
              try {
                filesByModId[nid] = await widget.apiService.fetchModFiles(nid);
              } catch (_) {}
            }),
          );
        }
        if (!mounted) return;
        updates = LocalModHealthService.verifyUpdatesAgainstModFiles(
          candidates: candidateUpdates,
          modsByFolder: {for (final e in inputs) e.folderName: e},
          modFilesByNexusId: filesByModId,
        );
      }

      // 写回前再按当前实时 _mods 过滤一次，避免查更新网络请求期间刚卸载/禁用的模组被脏写回来
      final liveByFolder = {for (final m in _mods) m.folderName: m};
      final filteredUpdates = <String, LocalModUpdateInfo>{};
      updates.forEach((folder, info) {
        final liveMod = liveByFolder[folder];
        if (liveMod == null || !liveMod.enabled) return;
        if (!LocalModHealthService.isRemoteVersionNewer(
          info.remoteVersion,
          liveMod.version,
        )) {
          return;
        }
        filteredUpdates[folder] = info;
      });

      final catalog = _computeLocalCatalog(_mods);
      setState(() {
        _availableUpdates = filteredUpdates;
        _resolvedNexusIds = catalog.resolvedIds;
        _modCategoryGroups = catalog.categoryGroups;
        _checkingUpdates = false;
        if (filteredUpdates.isNotEmpty) {
          _filterState = 4; // 自动切到「可更新」视图方便逐个处理
        } else if (_filterState == 4) {
          _filterState = 0;
        }
      });

      final checkedCount = smapiOfficial.isNotEmpty
          ? inputs.where((e) => e.uniqueId.trim().isNotEmpty).length
          : checkableNexusIds.length;
      if (filteredUpdates.isEmpty) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '已精准核对 $checkedCount 个模组，全部已是最新版本！',
            ),
          ),
        );
      } else {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '检测完成：确认有 ${filteredUpdates.length} 个模组存在新版本！点击对应卡片即可前往原 MOD 下载更新。',
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _checkingUpdates = false);
      messenger.showSnackBar(SnackBar(content: Text('检查 MOD 更新失败：$e')));
    }
  }

  /// 按名称或 UniqueID 直达/搜索 N 网原 MOD（供前置体检与红字急救箱一键补装使用）
  Future<void> _searchAndJumpByKeywordOrId(
    String nameOrUid, {
    int? knownNexusId,
  }) async {
    if (knownNexusId != null && knownNexusId > 0) {
      _pushDetail(knownNexusId);
      return;
    }
    final mappedId = LocalModHealthService.knownNexusIdForUniqueId(nameOrUid);
    if (mappedId != null && mappedId > 0) {
      _pushDetail(mappedId);
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final query = nameOrUid.contains('.')
        ? LocalModHealthService.friendlyNameForUniqueId(nameOrUid)
        : LocalModCatalogService.stripSubmoduleSuffixes(
            LocalModCatalogService.extractOriginalEnglishName(nameOrUid),
          );
    try {
      final res = await widget.apiService.fetchMods(keyword: query, count: 6);
      if (!mounted) return;
      if (res.mods.isNotEmpty) {
        _pushDetail(res.mods.first.modId, initialMod: res.mods.first);
      } else {
        messenger.showSnackBar(
          SnackBar(content: Text('暂未在 N 网找到「$query」，建议到 MOD 广场手动搜索')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('检索原 MOD 失败：$e')));
    }
  }

  /// 通过文件夹名启停指定本地模组（供前置体检一键启用、红字急救箱一键禁用调用）
  Future<void> _toggleModByFolderName(String folderName) async {
    final idx = _mods.indexWhere((m) => m.folderName == folderName);
    if (idx < 0) return;
    await _toggleModEnabled(_mods[idx]);
  }

  /// 打开「本地模组缺失前置一键体检」弹窗
  Future<void> _openMissingDepsSheet() async {
    List<ModDependencyAuditEntry> latestEntries() =>
        _missingDepEntries.values.toList()
          ..sort(
            (a, b) => a.modName.toLowerCase().compareTo(b.modName.toLowerCase()),
          );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MissingDepsAuditSheet(
        entries: latestEntries(),
        zhNames: Map<String, String>.from(_zhNames),
        getLatestEntries: latestEntries,
        getLatestZhNames: () => Map<String, String>.from(_zhNames),
        onEnableDisabledMod: _toggleModByFolderName,
        onOpenOrSearchDependency: (issue) => _searchAndJumpByKeywordOrId(
          issue.requiredUniqueId,
          knownNexusId: issue.knownNexusId,
        ),
      ),
    );
  }

  /// 打开「SMAPI 红字崩溃急救箱」弹窗（动态读取当前实时硬盘模组，自动滤除已卸载/已禁用历史报错）
  Future<void> _openSmapiLogDoctorSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SmapiLogDoctorSheet(
        modsDir: _currentModsDir,
        useAndroidShizuku: _useShizuku,
        installedMods: _buildHealthInputs(_mods),
        getLatestInstalledMods: () => _buildHealthInputs(_mods),
        hasLocalModsSnapshot: true,
        onDisableLocalMod: _toggleModByFolderName,
        onSearchOrOpenMod: _searchAndJumpByKeywordOrId,
      ),
    );
  }

  /// 打开「模组方案 / 预设切换」弹窗
  Future<void> _openModProfilesSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ModProfilesSheet(
        settingsService: widget.settingsService,
        currentMods: _buildHealthInputs(_mods),
        getLatestCurrentMods: () => _buildHealthInputs(_mods),
        modsDir: _currentModsDir,
        useAndroidShizuku: _useShizuku,
        onAppliedSwitch: () async {
          await _refreshAll();
          await _runWithoutSelfRefresh(() async {
            widget.settingsService.notifyLocalModsMutated();
          });
        },
      ),
    );
  }

  /// 打开「一键导出 MOD 分享清单」弹窗
  Future<void> _openShareListSheet() async {
    final items = _mods
        .map(
          (m) => ShareModItem(
            rawName: m.name,
            zhName: _zhNames[m.folderName] ?? '',
            version: m.version,
            author: m.author,
            categoryGroupId: _modCategoryGroups[m.folderName] ?? 'misc',
            nexusId: m.nexusId > 0
                ? m.nexusId
                : (_resolvedNexusIds[m.folderName] ?? 0),
            enabled: m.enabled,
          ),
        )
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ModShareListSheet(items: items),
    );
  }

  /// 打开集成式「模组配置中心」（集中调节全部支持 config.json 或 ConfigSchema 的本地 MOD）
  Future<void> _openModConfigCenter({String? focusFolderName}) async {
    final entries = _mods
        .where((m) => m.probe.isConfigurable)
        .map(
          (m) => ConfigurableModEntry(
            folderName: m.folderName,
            rawName: m.name,
            displayName: _zhNames[m.folderName]?.isNotEmpty == true
                ? _zhNames[m.folderName]!
                : m.name,
            version: m.version,
            author: m.author,
            categoryLabel:
                _categoryGroupLabel(_modCategoryGroups[m.folderName] ?? 'misc'),
            enabled: m.enabled,
            configRelPath: m.probe.configRelPath,
            contentJsonRelPath: m.probe.contentJsonRelPath,
            hasConfigSchema: m.probe.hasConfigSchema,
            hasConfigBackup: m.probe.hasConfigBackup,
          ),
        )
        .toList();

    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ModConfigCenterPage(
          mods: entries,
          modsDir: _currentModsDir,
          useAndroidShizuku: _useShizuku,
          translationService: widget.translationService,
          autoTranslate: widget.settingsService.settings.autoTranslate,
          initialFolderName: focusFolderName,
        ),
      ),
    );
    if (saved == true && mounted) {
      await _refreshAll();
    }
  }

  /// 从手机或电脑本地导入外部下载的 MOD 压缩包（.zip / .rar / .7z）一键智能安装
  Future<void> _importExternalArchive() async {
    final count = await ModArchiveInstallHelper.pickAndInstallExternalArchives(
      context: context,
      settingsService: widget.settingsService,
      installerService: widget.installerService,
      onOpenModDetail: (id) => _pushDetail(id),
    );
    if (count > 0 && mounted) {
      await _refreshAll();
    }
  }

  /// 一键跳转到对应原 MOD 的详情页（5 级智能回源：精确 ID → 本地兄弟模组/下载/历史/收藏零网络反查 → 还原英文原名并多级退化搜索 N 网 + 同作者打分）
  Future<void> _jumpToOriginalMod(LocalInstalledMod mod) async {
    final immediateId = mod.nexusId > 0
        ? mod.nexusId
        : (_resolvedNexusIds[mod.folderName] ?? 0);
    if (immediateId > 0) {
      _pushDetail(immediateId);
      return;
    }
    if (_resolvingJump.contains(mod.folderName)) return;
    setState(() => _resolvingJump.add(mod.folderName));
    final messenger = ScaffoldMessenger.of(context);
    try {
      final metas = _mods.map(_toModMeta).toList();
      final targetMeta = _toModMeta(mod);

      // 优先零网络从本机兄弟模组 / 下载记录 / 浏览历史 / 收藏清单精准反查
      final localId = LocalModCatalogService.resolveLocalNexusId(
        target: targetMeta,
        allLocalMods: metas,
        downloads: widget.settingsService.downloads,
        browsingHistory: widget.settingsService.browsingHistory,
        favoriteItems: widget.settingsService.favoriteItems,
        zhName: _zhNames[mod.folderName],
      );
      if (localId > 0) {
        if (mounted) {
          setState(() => _resolvedNexusIds[mod.folderName] = localId);
        }
        _pushDetail(localId);
        return;
      }

      // 还原被「列表已汉化」包裹的英文原名，并去除 [CP] 前缀和 - Portrait 等子包后缀逐级检索 N 网
      final searchCandidates = LocalModCatalogService.buildSearchCandidates(
        rawName: mod.name,
        folderName: mod.folderName,
      );
      final collected = <int, NexusMod>{};
      NexusMod? matched;

      for (final kw in searchCandidates) {
        final res = await widget.apiService.fetchMods(
          keyword: kw,
          count: 8,
        );
        if (!mounted) return;
        for (final item in res.mods) {
          if (item.modId > 0) collected[item.modId] = item;
        }
        matched = LocalModCatalogService.pickBestRemoteMatch(
          target: targetMeta,
          candidates: res.mods,
        );
        if (matched != null) break;
      }

      matched ??= LocalModCatalogService.pickBestRemoteMatch(
        target: targetMeta,
        candidates: collected.values.toList(),
      );

      if (!mounted) return;
      if (matched != null) {
        final hit = matched;
        if (hit.categoryName.trim().isNotEmpty) {
          await widget.settingsService.cacheModCategories({
            hit.modId: hit.categoryName,
          });
        }
        if (mounted) {
          setState(() {
            _resolvedNexusIds[mod.folderName] = hit.modId;
            _modCategoryGroups[mod.folderName] =
                LocalModCatalogService.classifyCategoryGroupId(
              mod: targetMeta,
              rawNexusCategory: hit.categoryName,
            );
          });
        }
        _pushDetail(hit.modId, initialMod: hit);
      } else {
        final cleanName =
            LocalModCatalogService.extractOriginalEnglishName(mod.name);
        messenger.showSnackBar(
          SnackBar(content: Text('未在 N 网找到与「$cleanName」匹配的 MOD')),
        );
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('匹配原 MOD 失败：$e')));
    } finally {
      if (mounted) setState(() => _resolvingJump.remove(mod.folderName));
    }
  }

  void _pushDetail(int modId, {NexusMod? initialMod}) {
    Navigator.of(context)
        .push(
      MaterialPageRoute(
        builder: (_) => ModDetailPage(
          modId: modId,
          initialMod: initialMod,
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
        ),
      ),
    )
        .then((_) {
      if (mounted) _refreshAll();
    });
  }

  /// 为缺少中文汉化的本地模组一键检索 N 网配套中文汉化包（弹窗直接选包下载安装）
  Future<void> _openFindTranslationSheet(LocalInstalledMod mod) async {
    final displayTitle = _zhNames[mod.folderName] ?? mod.name;
    final cleanEngName =
        LocalModCatalogService.extractOriginalEnglishName(mod.name);
    final effectiveModId = mod.nexusId > 0
        ? mod.nexusId
        : (_resolvedNexusIds[mod.folderName] ?? 0);
    final audit = _auditResults[mod.folderName];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _FindTranslationBottomSheet(
        modName: cleanEngName.isNotEmpty ? cleanEngName : mod.name,
        displayTitle: displayTitle,
        sourceModId: effectiveModId > 0 ? effectiveModId : null,
        auditHint: audit?.detailHint ?? '未检测到中文语言文件',
        apiService: widget.apiService,
        translationService: widget.translationService,
        autoTranslate: widget.settingsService.settings.autoTranslate,
        onSelectMod: (selected) {
          Navigator.pop(ctx);
          _pushDetail(selected.modId, initialMod: selected);
        },
      ),
    );
  }

  Future<Map<String, dynamic>?> _readManifestRecursive(
    Directory dir, {
    required int depth,
  }) async {
    final directFile = File(p.join(dir.path, 'manifest.json'));
    if (await directFile.exists()) return _parseManifestFile(directFile);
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

  Future<Map<String, dynamic>?> _parseManifestFile(File file) async {
    try {
      var raw = await file.readAsString();
      if (raw.startsWith('\uFEFF')) raw = raw.substring(1);
      // 兼容 SMAPI manifest.json 常见单行注释与尾逗号
      raw = raw.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
      raw = raw.replaceAllMapped(RegExp(r',(\s*[}\]])'), (m) => m.group(1)!);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  Future<void> _pickModsDir() async {
    final selected = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择星露谷物语 Mods 文件夹',
    );
    if (selected != null && selected.isNotEmpty) {
      await widget.settingsService.updateSettings(
        widget.settingsService.settings.copyWith(gameModsDir: selected),
      );
      await _refreshAll();
    }
  }

  Future<void> _autoDetectWindowsDir() async {
    final detected = await widget.installerService.detectWindowsModsDir();
    if (!mounted) return;
    if (detected != null) {
      await widget.settingsService.updateSettings(
        widget.settingsService.settings.copyWith(gameModsDir: detected),
      );
      await _refreshAll();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未自动找到星露谷 Mods 目录，请手动选择。')),
      );
    }
  }

  Future<void> _toggleModEnabled(LocalInstalledMod mod) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (Platform.isAndroid && _shizukuStatus == ShizukuStatus.ready) {
        final ok = await AndroidStorageService.shizukuToggleMod(
          _effectiveAndroidModsDir,
          mod.folderName,
        );
        if (!ok) throw Exception('重命名失败');
      } else {
        final parent = p.dirname(mod.dirPath);
        final newFolderName = mod.enabled
            ? '.${mod.folderName}'
            : mod.folderName.replaceFirst(RegExp(r'^\.+'), '');
        await Directory(mod.dirPath).rename(p.join(parent, newFolderName));
      }
      await _refreshAll();
      await _runWithoutSelfRefresh(() async {
        widget.settingsService.notifyLocalModsMutated();
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(mod.enabled ? '已禁用：${mod.name}' : '已启用：${mod.name}'),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('操作失败：$e')));
    }
  }

  Future<void> _deleteSingleMod(LocalInstalledMod mod) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认卸载模组'),
        content: Text('确定要删除「${_zhNames[mod.folderName] ?? mod.name}」吗？此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认卸载'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      if (Platform.isAndroid && _shizukuStatus == ShizukuStatus.ready) {
        final ok = await AndroidStorageService.shizukuDeleteMod(
          _effectiveAndroidModsDir,
          mod.folderName,
        );
        if (!ok) {
          throw Exception('Shizuku 删除目录失败，请确认 Shizuku 正在运行且游戏已关闭');
        }
      } else {
        final dir = Directory(mod.dirPath);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }

      // 0 毫秒乐观清除：立刻从全部筛选标签（已启用/缺前置/缺汉化/可更新/分类）与工具箱计数中彻底剔除
      final effectiveNexusId = mod.nexusId > 0
          ? mod.nexusId
          : (_resolvedNexusIds[mod.folderName] ?? 0);
      final remaining =
          _mods.where((m) => m.folderName != mod.folderName).toList();
      _applyScannedMods(remaining, triggerBackgroundJobs: false);

      // 同步复位「下载管理」与「MOD 详情页」的已安装状态，避免跨页面残留
      await _runWithoutSelfRefresh(() async {
        await widget.settingsService.markUninstalledForMod(
          nexusId: effectiveNexusId,
          modName: LocalModCatalogService.extractOriginalEnglishName(mod.name),
          folderName: mod.folderName,
        );
        widget.settingsService.notifyLocalModsMutated();
      });

      // 后台再完整重扫一次硬盘目录对齐最终真态
      await _refreshAll();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已卸载：${mod.name}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('卸载失败：$e')),
      );
    }
  }

  Future<void> _clearAllMods() async {
    if (_mods.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('警告：一键清空全部模组'),
        content: Text('确定要清空全部 ${_mods.length} 个已安装模组吗？此操作无法恢复！'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认一键清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    int deleted = 0;
    if (Platform.isAndroid && _shizukuStatus == ShizukuStatus.ready) {
      deleted =
          await AndroidStorageService.shizukuClearMods(_effectiveAndroidModsDir);
    } else {
      for (final mod in _mods) {
        try {
          await Directory(mod.dirPath).delete(recursive: true);
          deleted++;
        } catch (_) {}
      }
    }
    _applyScannedMods(<LocalInstalledMod>[], triggerBackgroundJobs: false);
    await _runWithoutSelfRefresh(() async {
      await widget.settingsService.markAllUninstalled();
      widget.settingsService.notifyLocalModsMutated();
    });
    await _refreshAll();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已清空 $deleted 个本地模组')),
    );
  }

  String get _currentModsDir => Platform.isAndroid
      ? _effectiveAndroidModsDir
      : widget.settingsService.settings.gameModsDir.trim();

  bool get _useShizuku =>
      Platform.isAndroid && _shizukuStatus == ShizukuStatus.ready;

  /// 打开「游戏内 MOD 汉化助手」底部面板（方案 A：GMCM 列表名一键汉化/还原 + 方案 B：i18n 一键机翻/清理）
  Future<void> _openInGameLocalizationTools() async {
    final canLocalizeNames = _mods
        .where(
          (m) =>
              m.enabled &&
              !m.probe.hasManifestBackup &&
              m.probe.manifestRelPath.isNotEmpty &&
              !widget.translationService.isMostlyChinese(m.name),
        )
        .toList();
    final backedUpNames =
        _mods.where((m) => m.probe.hasManifestBackup).toList();

    final canMachineI18n = _mods
        .where(
          (m) =>
              m.enabled &&
              _auditResults[m.folderName]?.status ==
                  LocalChineseStatus.missingChinese &&
              m.probe.i18nDefaultRelPath.isNotEmpty,
        )
        .toList();
    final generatedI18nMods =
        _mods.where((m) => m.probe.hasGeneratedZhI18n).toList();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.auto_fix_high_rounded,
                        size: 20,
                        color: Color(0xFF1B8A5A),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '游戏内 MOD 汉化助手',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '专治进游戏点开 GMCM 满屏英文分不清谁是谁、以及冷门 MOD 没汉化包的问题。所有修改均自动备份，随时一键无损还原。',
                    style: TextStyle(
                      fontSize: 11.8,
                      height: 1.4,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),

                  // 方案 A：GMCM 游戏内列表名汉化
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.list_alt_rounded,
                                size: 17,
                                color: Color(0xFF1B8A5A),
                              ),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  '游戏内 MOD 列表名汉化（GMCM 防迷路）',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '将 manifest.json 显示名改为「中文名 (英文原名)」，绝不碰 UniqueID 与前置依赖。当前可汉化 ${canLocalizeNames.length} 个，已汉化 ${backedUpNames.length} 个。',
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.42,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: canLocalizeNames.isEmpty
                                    ? null
                                    : () {
                                        Navigator.pop(ctx);
                                        _batchLocalizeManifestNames(
                                          canLocalizeNames,
                                        );
                                      },
                                icon: const Icon(
                                  Icons.translate_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  '一键汉化列表名 (${canLocalizeNames.length})',
                                ),
                              ),
                              if (backedUpNames.isNotEmpty)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _batchRestoreManifestNames(backedUpNames);
                                  },
                                  icon: const Icon(
                                    Icons.restore_rounded,
                                    size: 16,
                                  ),
                                  label: Text(
                                    '一键还原英文 (${backedUpNames.length})',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 方案 B：缺汉化 MOD 一键机翻生成 i18n/zh.json
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.subtitles_outlined,
                                size: 17,
                                color: Colors.purple.shade700,
                              ),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  '缺汉化 MOD 自动生成 i18n/zh.json',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '把含 i18n/default.json 的英文 MOD 菜单与设置项自动机翻生成 zh.json（严格保护 {{变量}} 占位符）。可生成 ${canMachineI18n.length} 个，已生成 ${generatedI18nMods.length} 个。\n提示：超过 500 条的大型剧情包批量时会自动跳过，建议用「找汉化」装社区人工精翻。',
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.42,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: canMachineI18n.isEmpty
                                    ? null
                                    : () {
                                        Navigator.pop(ctx);
                                        _batchGenerateMachineZhI18n(
                                          canMachineI18n,
                                        );
                                      },
                                icon: const Icon(
                                  Icons.bolt_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  '一键机翻缺汉化 (${canMachineI18n.length})',
                                ),
                              ),
                              if (generatedI18nMods.isNotEmpty)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _batchDeleteGeneratedZhI18n(
                                      generatedI18nMods,
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 16,
                                  ),
                                  label: Text(
                                    '清理全部机翻 (${generatedI18nMods.length})',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 方案 A：单个或批量汉化本地 MOD 的 manifest.json 显示名（含原版备份）
  Future<void> _batchLocalizeManifestNames(
    List<LocalInstalledMod> targets,
  ) async {
    if (targets.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    bool cancelled = false;
    int done = 0;
    int okCount = 0;
    String curLabel = '正在批量获取中文译名...';
    StateSetter? dialogSetState;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          dialogSetState = setS;
          return AlertDialog(
            title: const Text('正在汉化游戏内 MOD 列表名'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(curLabel, style: const TextStyle(fontSize: 12.5)),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: targets.isEmpty ? null : done / targets.length,
                ),
                const SizedBox(height: 6),
                Text(
                  '$done / ${targets.length}（已成功 $okCount 个）',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => cancelled = true,
                child: const Text('停止'),
              ),
            ],
          );
        },
      ),
    );

    try {
      // 先一次性批量翻译全部尚未缓存的英文模组名，极大提速且避免限流
      final zhList = await widget.translationService.translateBatchToZh(
        targets.map((m) => m.name).toList(),
      );
      for (int i = 0; i < targets.length; i++) {
        if (cancelled) break;
        final mod = targets[i];
        final zhName = (i < zhList.length && zhList[i].isNotEmpty)
            ? zhList[i]
            : (_zhNames[mod.folderName] ?? '');
        curLabel = '正在写入：${mod.name}';
        dialogSetState?.call(() {});

        if (zhName.isNotEmpty && zhName != mod.name) {
          final ok = await LocalModPatcherService.localizeModDisplayName(
            modsDir: _currentModsDir,
            folderName: mod.folderName,
            manifestRelPath: mod.probe.manifestRelPath,
            zhDisplayName: zhName,
            useAndroidShizuku: _useShizuku,
          );
          if (ok) okCount++;
        }
        done = i + 1;
        dialogSetState?.call(() {});
      }
    } finally {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    await _refreshAll();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          okCount > 0
              ? '已完成！成功将 $okCount 个 MOD 的游戏内列表名汉化为中英对照，重启游戏即可在 GMCM 看到中文！'
              : '未有可修改的新模组名称（可能已是中文或缺少 manifest.json）。',
        ),
      ),
    );
  }

  /// 方案 A：单个或批量一键还原原版英文 manifest.json
  Future<void> _batchRestoreManifestNames(
    List<LocalInstalledMod> targets,
  ) async {
    if (targets.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    int restored = 0;
    for (final mod in targets) {
      final ok = await LocalModPatcherService.restoreModDisplayName(
        modsDir: _currentModsDir,
        folderName: mod.folderName,
        manifestRelPath: mod.probe.manifestRelPath,
        useAndroidShizuku: _useShizuku,
      );
      if (ok) restored++;
    }
    await _refreshAll();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text('已无损还原 $restored 个 MOD 的原版英文 manifest.json！')),
    );
  }

  /// 方案 B：为单个缺汉化 MOD 生成机翻 `i18n/zh.json`（含超长包温馨确认与实时进度条）
  Future<void> _generateSingleMachineZhI18n(LocalInstalledMod mod) async {
    final messenger = ScaffoldMessenger.of(context);
    final entryCount = await LocalModPatcherService.countI18nEntries(
      modsDir: _currentModsDir,
      folderName: mod.folderName,
      i18nDefaultRelPath: mod.probe.i18nDefaultRelPath,
      useAndroidShizuku: _useShizuku,
    );
    if (!mounted) return;
    if (entryCount == 0) {
      messenger.showSnackBar(
        const SnackBar(content: Text('该模组的 i18n/default.json 为空或无法解析。')),
      );
      return;
    }
    if (entryCount > 500) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('文本条目较多提示'),
          content: Text(
            '「${_zhNames[mod.folderName] ?? mod.name}」的语言文件共有 $entryCount 条文本，属于较大型剧情/内容包。\n\n'
            '建议优先点「找汉化」安装社区人工精翻包；如果确定未找到精翻包，也可继续自动机翻（耗时约 ${(entryCount / 40).ceil() * 2} 秒，随时可一键删除还原）。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('继续自动机翻'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    bool cancelled = false;
    int done = 0;
    int total = entryCount;
    StateSetter? dialogSetState;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          dialogSetState = setS;
          return AlertDialog(
            title: Text(
              '正在机翻：${_zhNames[mod.folderName] ?? mod.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15.5),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '自动保护 {{变量}} 与游戏对话控制符，生成标准 i18n/zh.json...',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: total > 0 ? done / total : null,
                ),
                const SizedBox(height: 6),
                Text(
                  '已完成 $done / $total 条',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => cancelled = true,
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    );

    String? errMsg;
    int generated = 0;
    try {
      generated = await LocalModPatcherService.generateMachineZhI18n(
        modsDir: _currentModsDir,
        folderName: mod.folderName,
        i18nDefaultRelPath: mod.probe.i18nDefaultRelPath,
        translationService: widget.translationService,
        useAndroidShizuku: _useShizuku,
        onProgress: (d, t) {
          done = d;
          total = t;
          dialogSetState?.call(() {});
        },
        isCancelled: () => cancelled,
      );
    } catch (e) {
      errMsg = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    if (errMsg != null) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('机翻未完成：$errMsg')));
      return;
    }

    await _refreshAll();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '生成成功！已为「${_zhNames[mod.folderName] ?? mod.name}」写入 $generated 条中文至 i18n/zh.json，重启游戏即生效！',
        ),
      ),
    );
  }

  /// 方案 B：批量为中小型缺汉化 MOD 一键生成 `i18n/zh.json`（自动跳过 >500 条的大型剧情包）
  Future<void> _batchGenerateMachineZhI18n(
    List<LocalInstalledMod> targets,
  ) async {
    if (targets.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    bool cancelled = false;
    int modIdx = 0;
    int okMods = 0;
    int skippedLarge = 0;
    String statusLine = '准备扫描语言文件...';
    StateSetter? dialogSetState;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          dialogSetState = setS;
          return AlertDialog(
            title: const Text('批量机翻生成 i18n/zh.json'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(statusLine, style: const TextStyle(fontSize: 12.2)),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: targets.isEmpty ? null : modIdx / targets.length,
                ),
                const SizedBox(height: 6),
                Text(
                  '进度：$modIdx / ${targets.length}（已生成 $okMods 个${skippedLarge > 0 ? '，跳过大包 $skippedLarge 个' : ''}）',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => cancelled = true,
                child: const Text('停止'),
              ),
            ],
          );
        },
      ),
    );

    try {
      for (int i = 0; i < targets.length; i++) {
        if (cancelled) break;
        final mod = targets[i];
        final title = _zhNames[mod.folderName] ?? mod.name;
        statusLine = '正在检查：$title';
        dialogSetState?.call(() {});

        final count = await LocalModPatcherService.countI18nEntries(
          modsDir: _currentModsDir,
          folderName: mod.folderName,
          i18nDefaultRelPath: mod.probe.i18nDefaultRelPath,
          useAndroidShizuku: _useShizuku,
        );
        if (count == 0) {
          modIdx = i + 1;
          dialogSetState?.call(() {});
          continue;
        }
        if (count > 500) {
          skippedLarge++;
          modIdx = i + 1;
          dialogSetState?.call(() {});
          continue;
        }

        try {
          await LocalModPatcherService.generateMachineZhI18n(
            modsDir: _currentModsDir,
            folderName: mod.folderName,
            i18nDefaultRelPath: mod.probe.i18nDefaultRelPath,
            translationService: widget.translationService,
            useAndroidShizuku: _useShizuku,
            onProgress: (d, t) {
              statusLine = '正在翻译：$title（$d / $t 条）';
              dialogSetState?.call(() {});
            },
            isCancelled: () => cancelled,
          );
          okMods++;
        } catch (_) {}
        modIdx = i + 1;
        dialogSetState?.call(() {});
      }
    } finally {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    await _refreshAll();
    if (!mounted) return;
    final skipTip = skippedLarge > 0
        ? '；另有 $skippedLarge 个超大包(>500条)已跳过，建议单点「找汉化」装人工精翻。'
        : '，重启游戏即可看到中文设置项！';
    messenger.showSnackBar(
      SnackBar(content: Text('批量完成：成功为 $okMods 个 MOD 生成了 i18n/zh.json$skipTip')),
    );
  }

  /// 方案 B：删除单个或全部由星露谷NW生成的机翻 `i18n/zh.json`
  Future<void> _batchDeleteGeneratedZhI18n(
    List<LocalInstalledMod> targets,
  ) async {
    if (targets.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    int deleted = 0;
    for (final mod in targets) {
      final ok = await LocalModPatcherService.deleteGeneratedZhI18n(
        modsDir: _currentModsDir,
        folderName: mod.folderName,
        i18nDefaultRelPath: mod.probe.i18nDefaultRelPath,
        useAndroidShizuku: _useShizuku,
      );
      if (ok) deleted++;
    }
    await _refreshAll();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text('已清理 $deleted 个 MOD 的自动机翻 zh.json！')),
    );
  }

  IconData _categoryGroupIcon(String iconName) {
    switch (iconName) {
      case 'explore':
        return Icons.explore_outlined;
      case 'palette':
        return Icons.palette_outlined;
      case 'face':
        return Icons.face_retouching_natural_outlined;
      case 'build':
        return Icons.build_outlined;
      case 'agriculture':
        return Icons.agriculture_outlined;
      case 'extension':
        return Icons.extension_outlined;
      case 'category':
        return Icons.category_outlined;
      default:
        return Icons.apps_rounded;
    }
  }

  String _categoryGroupLabel(String groupId) {
    for (final g in ModCategoryGroup.allGroups) {
      if (g.id == groupId) return g.label;
    }
    return '其他综合';
  }

  @override
  Widget build(BuildContext context) {
    final isAndroidShizukuReady =
        Platform.isAndroid && _shizukuStatus == ShizukuStatus.ready;
    final modsDir = Platform.isAndroid
        ? _effectiveAndroidModsDir
        : widget.settingsService.settings.gameModsDir.trim();
    final canShowList = Platform.isAndroid
        ? (isAndroidShizukuReady ||
            (widget.settingsService.settings.gameModsDir.trim().isNotEmpty &&
                !widget.settingsService.settings.gameModsDir
                    .contains('Android/data')))
        : modsDir.isNotEmpty;

    final query = _searchCtrl.text.trim().toLowerCase();
    // 第一层：按启用状态与搜索词筛选，并据此实时统计下方大厅同款各分类数量
    final statusFiltered = _mods.where((m) {
      if (_filterState == 1 && !m.enabled) return false;
      if (_filterState == 2 && m.enabled) return false;
      if (_filterState == 3) {
        final st = _auditResults[m.folderName]?.status;
        if (!m.enabled || st != LocalChineseStatus.missingChinese) return false;
      }
      if (_filterState == 4 && !_availableUpdates.containsKey(m.folderName)) {
        return false;
      }
      if (_filterState == 5 && !_missingDepEntries.containsKey(m.folderName)) {
        return false;
      }
      if (query.isNotEmpty) {
        final zhName = _zhNames[m.folderName] ?? '';
        final zhDesc = _zhDescs[m.folderName] ?? '';
        final catLabel = _categoryGroupLabel(
          _modCategoryGroups[m.folderName] ?? 'misc',
        );
        final hay =
            '${m.name} $zhName ${m.author} ${m.folderName} ${m.description} $zhDesc ${m.nexusId} $catLabel'
                .toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList();

    final categoryCounts = <String, int>{};
    for (final m in statusFiltered) {
      final gid = _modCategoryGroups[m.folderName] ?? 'misc';
      categoryCounts[gid] = (categoryCounts[gid] ?? 0) + 1;
    }

    // 第二层：叠加 MOD 广场同款分类筛选
    final visible = _selectedCategoryGroupId == 'all'
        ? statusFiltered
        : statusFiltered
            .where(
              (m) =>
                  (_modCategoryGroups[m.folderName] ?? 'misc') ==
                  _selectedCategoryGroupId,
            )
            .toList();

    final enabledCount = _mods.where((m) => m.enabled).length;
    final disabledCount = _mods.length - enabledCount;
    final missingZhCount = _mods
        .where(
          (m) =>
              m.enabled &&
              _auditResults[m.folderName]?.status ==
                  LocalChineseStatus.missingChinese,
        )
        .length;
    final updateCount = _availableUpdates.length;
    final missingDepCount = _missingDepEntries.length;
    final profileCount = widget.settingsService.modProfiles.length;
    final configurableCount = _mods.where((m) => m.probe.isConfigurable).length;
    final hasToolboxAlert = updateCount > 0 || missingDepCount > 0;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('本地模组'),
            if (canShowList)
              Text(
                isAndroidShizukuReady
                    ? '⚡ Shizuku 已连接 · ${_mods.length} 个模组'
                    : '${p.basename(modsDir)} · ${_mods.length} 个模组',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: [
          if (canShowList)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Badge(
                isLabelVisible: hasToolboxAlert,
                smallSize: 7,
                backgroundColor: missingDepCount > 0
                    ? const Color(0xFFDC2626)
                    : const Color(0xFF1B8A5A),
                offset: const Offset(-4, 4),
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                  ),
                  onPressed: () => _openToolboxSheet(
                    configurableCount: configurableCount,
                    updateCount: updateCount,
                    missingDepCount: missingDepCount,
                    profileCount: profileCount,
                  ),
                  icon: _checkingUpdates
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : const Icon(Icons.grid_view_rounded, size: 15.5),
                  label: Text(
                    _checkingUpdates ? '查更新中' : '工具箱',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: '刷新状态与目录',
            onPressed: _refreshAll,
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
          if (canShowList)
            PopupMenuButton<String>(
              tooltip: '目录与管理',
              icon: const Icon(Icons.more_vert_rounded, size: 20),
              onSelected: (act) {
                if (act == 'pick_dir') {
                  _pickModsDir();
                } else if (act == 'show_path') {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('当前 Mods 目录：$modsDir')),
                  );
                } else if (act == 'clear_all') {
                  _clearAllMods();
                }
              },
              itemBuilder: (_) => [
                if (!Platform.isAndroid)
                  const PopupMenuItem(
                    value: 'pick_dir',
                    child: Text('切换游戏 Mods 目录'),
                  ),
                const PopupMenuItem(
                  value: 'show_path',
                  child: Text('查看当前 Mods 完整路径'),
                ),
                if (_mods.isNotEmpty)
                  PopupMenuItem(
                    value: 'clear_all',
                    child: Text(
                      '一键清空全部模组',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
              ],
            ),
        ],
      ),
      body: !canShowList
          ? (Platform.isAndroid
              ? _buildAndroidShizukuGuide(context)
              : _buildWindowsBindGuide(context))
          : Column(
              children: [
                // 极简三层顶部：搜索框 + 状态筛选行 + 大厅分类筛选行
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          hintText: '搜索中文名、英文原名、作者或文件夹...',
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          suffixIcon: _searchCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 16),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              label: Text(
                                '全部 (${_mods.length})',
                                style: const TextStyle(fontSize: 11.2),
                              ),
                              selected: _filterState == 0,
                              onSelected: (_) =>
                                  setState(() => _filterState = 0),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              label: Text(
                                '已启用 ($enabledCount)',
                                style: const TextStyle(fontSize: 11.2),
                              ),
                              selected: _filterState == 1,
                              onSelected: (_) =>
                                  setState(() => _filterState = 1),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              label: Text(
                                '已禁用 ($disabledCount)',
                                style: const TextStyle(fontSize: 11.2),
                              ),
                              selected: _filterState == 2,
                              onSelected: (_) =>
                                  setState(() => _filterState = 2),
                            ),
                            if (updateCount > 0) ...[
                              const SizedBox(width: 6),
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                avatar: Icon(
                                  Icons.system_update_alt_rounded,
                                  size: 13.5,
                                  color: _filterState == 4
                                      ? theme.colorScheme.onSecondaryContainer
                                      : const Color(0xFF1B8A5A),
                                ),
                                label: Text(
                                  '可更新 ($updateCount)',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w700,
                                    color: _filterState == 4
                                        ? null
                                        : const Color(0xFF1B8A5A),
                                  ),
                                ),
                                selected: _filterState == 4,
                                onSelected: (_) =>
                                    setState(() => _filterState = 4),
                              ),
                            ],
                            if (missingDepCount > 0) ...[
                              const SizedBox(width: 6),
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                avatar: Icon(
                                  Icons.account_tree_outlined,
                                  size: 13.5,
                                  color: _filterState == 5
                                      ? theme.colorScheme.onSecondaryContainer
                                      : const Color(0xFFDC2626),
                                ),
                                label: Text(
                                  '缺前置 ($missingDepCount)',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w700,
                                    color: _filterState == 5
                                        ? null
                                        : const Color(0xFFB91C1C),
                                  ),
                                ),
                                selected: _filterState == 5,
                                onSelected: (_) =>
                                    setState(() => _filterState = 5),
                              ),
                            ],
                            const SizedBox(width: 6),
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              avatar: Icon(
                                Icons.translate_rounded,
                                size: 13.5,
                                color: _filterState == 3
                                    ? theme.colorScheme.onSecondaryContainer
                                    : (missingZhCount > 0
                                        ? const Color(0xFFD97706)
                                        : theme.colorScheme.outline),
                              ),
                              label: Text(
                                '缺汉化 ($missingZhCount)',
                                style: TextStyle(
                                  fontSize: 11.2,
                                  fontWeight: missingZhCount > 0
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: _filterState == 3
                                      ? null
                                      : (missingZhCount > 0
                                          ? const Color(0xFFB45309)
                                          : null),
                                ),
                              ),
                              selected: _filterState == 3,
                              onSelected: (_) =>
                                  setState(() => _filterState = 3),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 5),
                      // 大厅同款分类筛选行（与上方状态筛选实时联动）
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (int i = 0;
                                i < ModCategoryGroup.allGroups.length;
                                i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              Builder(
                                builder: (_) {
                                  final g = ModCategoryGroup.allGroups[i];
                                  final isAll = g.id == 'all';
                                  final count = isAll
                                      ? statusFiltered.length
                                      : (categoryCounts[g.id] ?? 0);
                                  final selected =
                                      _selectedCategoryGroupId == g.id;
                                  final labelText = isAll
                                      ? '全部分类 ($count)'
                                      : '${g.label} ($count)';
                                  return ChoiceChip(
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    avatar: Icon(
                                      _categoryGroupIcon(g.iconName),
                                      size: 13.5,
                                      color: selected
                                          ? theme
                                              .colorScheme.onSecondaryContainer
                                          : (count > 0
                                              ? theme.colorScheme.primary
                                              : theme.colorScheme.outline),
                                    ),
                                    label: Text(
                                      labelText,
                                      style: TextStyle(
                                        fontSize: 11.2,
                                        color: selected
                                            ? null
                                            : (count == 0
                                                ? theme.colorScheme.outline
                                                : null),
                                      ),
                                    ),
                                    selected: selected,
                                    onSelected: (_) => setState(
                                      () => _selectedCategoryGroupId = g.id,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _scanning
                      ? const Center(child: CircularProgressIndicator())
                      : _scanError != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _scanError!,
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 12),
                                    FilledButton.tonalIcon(
                                      onPressed: _refreshAll,
                                      icon: const Icon(Icons.refresh_rounded,
                                          size: 17),
                                      label: const Text('重试扫描'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : visible.isEmpty
                              ? const Center(
                                  child: Text('当前 Mods 目录下暂无符合条件的模组'),
                                )
                              : RefreshIndicator(
                                  onRefresh: _refreshAll,
                                  child: ListView.separated(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      2,
                                      12,
                                      24,
                                    ),
                                    itemCount: visible.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(height: 8),
                                    itemBuilder: (context, idx) =>
                                        _buildModTile(visible[idx]),
                                  ),
                                ),
                ),
              ],
            ),
    );
  }

  Widget _buildAndroidShizukuGuide(BuildContext context) {
    final theme = Theme.of(context);
    String title;
    String desc;
    Widget primaryAction;

    switch (_shizukuStatus) {
      case ShizukuStatus.permissionNeeded:
        title = 'Shizuku 已运行，点击一键授权';
        desc = '检测到你手机上的 Shizuku 服务正在运行！只需点下方按钮允许星露谷NW接入，即可立即直接管理 Android/data 下的星露谷 Mods 目录，并解锁一键静默装入 SMAPI。';
        primaryAction = FilledButton.icon(
          onPressed: () async {
            final ok = await AndroidStorageService.requestShizukuPermission();
            if (ok) {
              await _refreshAll();
            } else if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('未获得授权，请在弹窗中点击「始终允许」。')),
              );
            }
          },
          icon: const Icon(Icons.verified_user_rounded, size: 17),
          label: const Text('一键授予 Shizuku 权限'),
        );
        break;
      case ShizukuStatus.notRunning:
        title = '已安装 Shizuku，但服务尚未启动';
        desc = '请点下方按钮打开 Shizuku 并点击「启动」（通过手机无线调试），启动完成后回到星露谷NW点「立即连接」即可直接穿透管理 Android/data/abc.smapi.gameloader/files/Mods。';
        primaryAction = Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: () => AndroidStorageService.openShizukuApp(),
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              label: const Text('打开 Shizuku 去启动'),
            ),
            FilledButton.tonalIcon(
              onPressed: _refreshAll,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('已启动，立即连接'),
            ),
          ],
        );
        break;
      default:
        title = '启用 Shizuku，直接管理 SMAPI 模组';
        desc = 'Android 14/15 系统默认锁死了第三方软件访问 Android/data。\n'
            '安装开源工具 Shizuku（免 Root，与 MT 管理器 / ZArchiver 同款方案）并开启无线调试启动后，星露谷NW 就能直接扫描、启停、清空游戏里的 MOD，并支持下载完一键静默装入 SMAPI！';
        primaryAction = Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: () => launchUrl(
                Uri.parse('https://shizuku.rikka.app/zh-hans/download/'),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.download_rounded, size: 17),
              label: const Text('前往下载 Shizuku'),
            ),
            FilledButton.tonalIcon(
              onPressed: _refreshAll,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('检测 Shizuku 状态'),
            ),
          ],
        );
        break;
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.bolt_rounded,
                  size: 46,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 10),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  desc,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),
                primaryAction,
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWindowsBindGuide(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.extension_outlined,
              size: 52,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 12),
            const Text(
              '尚未绑定星露谷 Mods 目录',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            const Text(
              '绑定星露谷游戏目录下的 Mods 文件夹后，即可自动翻译模组名并直接管理全部已安装模组。',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _pickModsDir,
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  label: const Text('选择 Mods 文件夹'),
                ),
                OutlinedButton.icon(
                  onPressed: _autoDetectWindowsDir,
                  icon: const Icon(Icons.search_rounded, size: 17),
                  label: const Text('自动检测 Steam/GOG 目录'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 收纳式「模组工具箱」底部面板：将 8 项进阶功能以清爽卡片网格集中呈现，彻底告别顶部堆叠
  Future<void> _openToolboxSheet({
    required int configurableCount,
    required int updateCount,
    required int missingDepCount,
    required int profileCount,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final isWide = MediaQuery.of(ctx).size.width >= 640;

        Widget buildGridItem({
          required IconData icon,
          required String title,
          required String subtitle,
          required Color color,
          required VoidCallback? onTap,
          String? badge,
        }) {
          final disabled = onTap == null;
          return Material(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: disabled ? 0.25 : 0.55),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: disabled
                  ? null
                  : () {
                      Navigator.pop(ctx);
                      onTap();
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: disabled ? 0.08 : 0.14),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(
                        icon,
                        size: 18,
                        color: disabled ? theme.colorScheme.outline : color,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.8,
                                    fontWeight: FontWeight.w700,
                                    color: disabled
                                        ? theme.colorScheme.outline
                                        : theme.colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              if (badge != null && badge.isNotEmpty) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: color.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    badge,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      color: color,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 1.5),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.8,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final items = [
          buildGridItem(
            icon: Icons.tune_rounded,
            title: '模组配置中心',
            subtitle: configurableCount > 0 ? '游戏外可视化调参数' : '暂无可调配置模组',
            color: theme.colorScheme.primary,
            badge: configurableCount > 0 ? '$configurableCount' : null,
            onTap: _mods.isEmpty ? null : () => _openModConfigCenter(),
          ),
          buildGridItem(
            icon: Icons.system_update_alt_rounded,
            title: '查 MOD 更新',
            subtitle: updateCount > 0 ? '发现可升级新版本' : '批量核对 N 网新版',
            color: const Color(0xFF1B8A5A),
            badge: updateCount > 0 ? '$updateCount' : null,
            onTap: _checkingUpdates || _mods.isEmpty
                ? null
                : _checkAllModUpdates,
          ),
          buildGridItem(
            icon: Icons.medical_services_outlined,
            title: '红字急救箱',
            subtitle: '诊断 SMAPI 崩溃日志',
            color: const Color(0xFFDC2626),
            onTap: _openSmapiLogDoctorSheet,
          ),
          buildGridItem(
            icon: Icons.account_tree_outlined,
            title: '缺失前置体检',
            subtitle: missingDepCount > 0 ? '排查漏装或被禁用前置' : '当前前置均已齐全',
            color: missingDepCount > 0
                ? const Color(0xFFDC2626)
                : const Color(0xFF1B8A5A),
            badge: missingDepCount > 0 ? '$missingDepCount' : null,
            onTap: _mods.isEmpty ? null : _openMissingDepsSheet,
          ),
          buildGridItem(
            icon: Icons.file_upload_outlined,
            title: '导入压缩包',
            subtitle: '安装外部 ZIP/RAR/7Z',
            color: const Color(0xFF2563EB),
            onTap: _importExternalArchive,
          ),
          buildGridItem(
            icon: Icons.auto_fix_high_rounded,
            title: '游戏内汉化',
            subtitle: '列表名汉化与自动机翻',
            color: const Color(0xFFD97706),
            onTap: _mods.isEmpty ? null : _openInGameLocalizationTools,
          ),
          buildGridItem(
            icon: Icons.layers_outlined,
            title: '模组方案预设',
            subtitle: '单人/联机档一键切换',
            color: const Color(0xFF7C3AED),
            badge: profileCount > 0 ? '$profileCount' : null,
            onTap: _mods.isEmpty ? null : _openModProfilesSheet,
          ),
          buildGridItem(
            icon: Icons.ios_share_rounded,
            title: '导出分享清单',
            subtitle: '社区发帖 / Markdown',
            color: const Color(0xFF0D9488),
            onTap: _mods.isEmpty ? null : _openShareListSheet,
          ),
        ];

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '本地模组工具箱',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                GridView.count(
                  crossAxisCount: isWide ? 3 : 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: isWide ? 3.0 : 2.55,
                  children: items,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildModTile(LocalInstalledMod mod) {
    final theme = Theme.of(context);
    final autoZh = widget.settingsService.settings.autoTranslate;
    final zhName = autoZh ? _zhNames[mod.folderName] : null;
    final zhDesc = autoZh ? _zhDescs[mod.folderName] : null;
    final cleanEngName =
        LocalModCatalogService.extractOriginalEnglishName(mod.name);
    // 列表已汉化后 mod.name 形如 "中文 (English)"，主标题去掉重复英文括号、副标题只显示纯净英文原名
    final strippedPrimaryFromManifest = mod.probe.hasManifestBackup &&
            cleanEngName != mod.name &&
            mod.name.endsWith('($cleanEngName)')
        ? mod.name
            .substring(0, mod.name.length - cleanEngName.length - 2)
            .trim()
        : mod.name;
    final displayTitle = (zhName != null && zhName.isNotEmpty)
        ? zhName
        : strippedPrimaryFromManifest;
    final secondarySubtitle = cleanEngName.isNotEmpty &&
            cleanEngName.toLowerCase() != displayTitle.toLowerCase()
        ? cleanEngName
        : '';
    final displayDesc =
        (zhDesc != null && zhDesc.isNotEmpty) ? zhDesc : mod.description;
    final isJumping = _resolvingJump.contains(mod.folderName);
    final audit = _auditResults[mod.folderName];
    final updateInfo = _availableUpdates[mod.folderName];
    final depEntry = _missingDepEntries[mod.folderName];
    final isMissingZh = audit?.status == LocalChineseStatus.missingChinese;
    final isMachineZh =
        audit?.status == LocalChineseStatus.machineTranslatedChinese;
    final canGenMachineZh =
        isMissingZh && mod.probe.i18nDefaultRelPath.isNotEmpty;

    Color zhBadgeColor(LocalChineseStatus st) {
      switch (st) {
        case LocalChineseStatus.builtInChinese:
        case LocalChineseStatus.installedTranslationPack:
          return const Color(0xFF1B8A5A);
        case LocalChineseStatus.machineTranslatedChinese:
          return Colors.purple.shade700;
        case LocalChineseStatus.isTranslationPackSelf:
          return Colors.blue.shade700;
        case LocalChineseStatus.noTranslationNeeded:
          return theme.colorScheme.outline;
        case LocalChineseStatus.missingChinese:
          return const Color(0xFFD97706);
      }
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _jumpToOriginalMod(mod),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: mod.enabled ? Colors.green : Colors.grey,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: mod.enabled
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.outline,
                          ),
                        ),
                        if (secondarySubtitle.isNotEmpty)
                          Text(
                            secondarySubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Transform.scale(
                    scale: 0.82,
                    child: Switch(
                      value: mod.enabled,
                      onChanged: (_) => _toggleModEnabled(mod),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer
                          .withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'v${mod.version}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (updateInfo != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1B8A5A).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.arrow_upward_rounded,
                            size: 11,
                            color: Color(0xFF1B8A5A),
                          ),
                          const SizedBox(width: 2),
                          Text(
                            '新版 v${updateInfo.remoteVersion}',
                            style: const TextStyle(
                              fontSize: 10.2,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1B8A5A),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (depEntry != null && depEntry.hasIssues)
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: _openMissingDepsSheet,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFDC2626).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '缺前置 (${depEntry.issues.length})',
                          style: const TextStyle(
                            fontSize: 10.2,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFB91C1C),
                          ),
                        ),
                      ),
                    ),
                  if (mod.nexusId > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer
                            .withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '#${mod.nexusId}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _categoryGroupLabel(
                        _modCategoryGroups[mod.folderName] ?? 'misc',
                      ),
                      style: TextStyle(
                        fontSize: 10.2,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (audit != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: zhBadgeColor(audit.status)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isMissingZh
                                ? Icons.translate_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 11,
                            color: zhBadgeColor(audit.status),
                          ),
                          const SizedBox(width: 3),
                          Text(
                            audit.status.label,
                            style: TextStyle(
                              fontSize: 10.2,
                              fontWeight: FontWeight.w700,
                              color: zhBadgeColor(audit.status),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (mod.probe.hasManifestBackup)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1B8A5A).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        '列表已汉化',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1B8A5A),
                        ),
                      ),
                    ),
                  Text('作者: ${mod.author}',
                      style: const TextStyle(fontSize: 11.5)),
                ],
              ),
              if (audit != null &&
                  (isMissingZh ||
                      isMachineZh ||
                      audit.status ==
                          LocalChineseStatus.installedTranslationPack ||
                      (audit.status == LocalChineseStatus.builtInChinese &&
                          (mod.probe.defaultI18nHasChinese ||
                              mod.probe.contentHasChinese)))) ...[
                const SizedBox(height: 3),
                Text(
                  audit.detailHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.8,
                    color: isMissingZh
                        ? const Color(0xFFB45309)
                        : (isMachineZh
                            ? Colors.purple.shade700
                            : const Color(0xFF1B8A5A)),
                  ),
                ),
              ],
              if (displayDesc.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  displayDesc,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (isMissingZh)
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        backgroundColor:
                            const Color(0xFFD97706).withValues(alpha: 0.16),
                        foregroundColor: const Color(0xFFB45309),
                      ),
                      onPressed: () => _openFindTranslationSheet(mod),
                      icon: const Icon(Icons.translate_rounded, size: 13.5),
                      label: const Text(
                        '找汉化',
                        style: TextStyle(
                          fontSize: 11.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  if (canGenMachineZh)
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        backgroundColor:
                            Colors.purple.withValues(alpha: 0.14),
                        foregroundColor: Colors.purple.shade700,
                      ),
                      onPressed: () => _generateSingleMachineZhI18n(mod),
                      icon: const Icon(Icons.bolt_rounded, size: 13.5),
                      label: const Text(
                        '机翻生成',
                        style: TextStyle(
                          fontSize: 11.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  if (isMachineZh)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                      ),
                      onPressed: () => _batchDeleteGeneratedZhI18n([mod]),
                      icon: Icon(
                        Icons.restore_rounded,
                        size: 13.5,
                        color: Colors.purple.shade700,
                      ),
                      label: Text(
                        '删机翻',
                        style: TextStyle(
                          fontSize: 11.2,
                          color: Colors.purple.shade700,
                        ),
                      ),
                    ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                    ),
                    onPressed:
                        isJumping ? null : () => _jumpToOriginalMod(mod),
                    icon: isJumping
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.open_in_new_rounded, size: 13.5),
                    label: Text(
                      isJumping ? '匹配中...' : '原 MOD',
                      style: const TextStyle(fontSize: 11.2),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    onSelected: (act) {
                      if (act == 'config') {
                        _openModConfigCenter(focusFolderName: mod.folderName);
                      } else if (act == 'localize_name') {
                        _batchLocalizeManifestNames([mod]);
                      } else if (act == 'restore_name') {
                        _batchRestoreManifestNames([mod]);
                      } else if (act == 'find_zh') {
                        _openFindTranslationSheet(mod);
                      } else if (act == 'delete') {
                        _deleteSingleMod(mod);
                      }
                    },
                    itemBuilder: (_) => [
                      if (mod.probe.isConfigurable)
                        const PopupMenuItem(
                          value: 'config',
                          child: Text('调整模组参数配置 (config.json)'),
                        ),
                      if (!mod.probe.hasManifestBackup &&
                          mod.probe.manifestRelPath.isNotEmpty &&
                          !widget.translationService.isMostlyChinese(mod.name))
                        const PopupMenuItem(
                          value: 'localize_name',
                          child: Text('汉化游戏内列表名 (GMCM)'),
                        ),
                      if (mod.probe.hasManifestBackup)
                        const PopupMenuItem(
                          value: 'restore_name',
                          child: Text('还原原版英文列表名'),
                        ),
                      const PopupMenuItem(
                        value: 'find_zh',
                        child: Text('搜索 N 网配套汉化包'),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          '卸载该模组',
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 本地模组「一键找汉化」底部弹出搜索框：实时从 N 网检索该 MOD 的配套中文汉化包并点击直达安装
class _FindTranslationBottomSheet extends StatefulWidget {
  const _FindTranslationBottomSheet({
    required this.modName,
    required this.displayTitle,
    required this.sourceModId,
    required this.auditHint,
    required this.apiService,
    required this.translationService,
    required this.autoTranslate,
    required this.onSelectMod,
  });

  final String modName;
  final String displayTitle;
  final int? sourceModId;
  final String auditHint;
  final NexusApiService apiService;
  final TranslationService translationService;
  final bool autoTranslate;
  final void Function(NexusMod mod) onSelectMod;

  @override
  State<_FindTranslationBottomSheet> createState() =>
      _FindTranslationBottomSheetState();
}

class _FindTranslationBottomSheetState
    extends State<_FindTranslationBottomSheet> {
  List<NexusMod> _results = [];
  final Map<int, String> _zhTitles = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      List<ModRequirement> requiringMods = const [];
      if (widget.sourceModId != null && widget.sourceModId! > 0) {
        final detail =
            await widget.apiService.fetchModDetail(widget.sourceModId!);
        requiringMods = detail?.requiringMods ?? const [];
      }
      final list = await widget.apiService.fetchChineseTranslations(
        modName: widget.modName,
        sourceModId: widget.sourceModId,
        requiringMods: requiringMods,
        limit: 12,
      );
      if (!mounted) return;
      setState(() {
        _results = list;
        _loading = false;
      });
      if (widget.autoTranslate && list.isNotEmpty) {
        final tr = await widget.translationService.translateBatchToZh(
          list.map((e) => e.name).toList(),
        );
        if (mounted) {
          setState(() {
            for (int i = 0; i < list.length && i < tr.length; i++) {
              if (tr[i].isNotEmpty && tr[i] != list[i].name) {
                _zhTitles[list[i].modId] = tr[i];
              }
            }
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }


  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.translate_rounded,
                    size: 20,
                    color: Color(0xFF1B8A5A),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '为「${widget.displayTitle}」找汉化',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          widget.auditHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(strokeWidth: 2.5),
                        SizedBox(height: 10),
                        Text(
                          '正在检索 N 网配套中文汉化包...',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('搜索失败：$_error', textAlign: TextAlign.center),
                        const SizedBox(height: 10),
                        FilledButton.tonal(
                          onPressed: _search,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_results.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      '暂未在 N 网搜到「${widget.modName}」的独立中文汉化包。\n提示：部分小众 MOD 汉化可能发布在 B站/贴吧，或点开原 MOD 检查是否已更新内置中文。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 7),
                    itemBuilder: (context, idx) {
                      final item = _results[idx];
                      final zh = _zhTitles[item.modId];
                      final showZh = zh != null && zh.isNotEmpty;
                      return Material(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(10),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => widget.onSelectMod(item),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1B8A5A)
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Center(
                                    child: Text(
                                      '汉',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF1B8A5A),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        showZh ? zh : item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (showZh && zh != item.name)
                                        Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: theme.colorScheme.outline,
                                          ),
                                        ),
                                      const SizedBox(height: 3),
                                      Text(
                                        [
                                          if (item.version.isNotEmpty)
                                            'v${item.version}',
                                          if (item.endorsements > 0)
                                            '👍 ${StardewTheme.formatCount(item.endorsements)}',
                                          if (item.downloads > 0)
                                            '⬇️ ${StardewTheme.formatCount(item.downloads)}',
                                          if (item.updatedAt != null)
                                            '更新 ${DateFormat('yyyy-MM-dd').format(item.updatedAt!.toLocal())}',
                                        ].join('  ·  '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: theme.colorScheme.outline,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
