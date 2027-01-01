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
import '../../services/mod_installer_service.dart';
import '../../services/mod_localization_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import '../theme/stardew_theme.dart';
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
  final Set<String> _resolvingJump = {};
  bool _scanning = false;
  String? _scanError;
  int _filterState = 0; // 0: 全部, 1: 已启用, 2: 已禁用, 3: 缺汉化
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
    if (mounted) _refreshAll();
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

  /// 检测环境权限/Shizuku 状态并自动扫描已安装模组
  Future<void> _refreshAll() async {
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
        final isEnabled = !folderName.startsWith('.');
        final manifest = await _readManifestRecursive(entity, depth: 0);
        final probe = await ModLocalizationService.probeLocalDirectory(entity);
        found.add(
          LocalInstalledMod(
            dirPath: entity.path,
            folderName: folderName,
            name: manifest?['Name']?.toString() ??
                (isEnabled ? folderName : folderName.substring(1)),
            version: manifest?['Version']?.toString() ?? '-',
            author: manifest?['Author']?.toString() ?? '未知作者',
            description: manifest?['Description']?.toString() ?? '',
            uniqueId: manifest?['UniqueID']?.toString() ?? '',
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

  void _applyScannedMods(List<LocalInstalledMod> found) {
    found.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    final auditMap = ModLocalizationService.auditInstalledMods(
      found
          .map(
            (m) => (
              key: m.folderName,
              name: m.name,
              folderName: m.folderName,
              nexusId: m.nexusId,
              enabled: m.enabled,
              probe: m.probe,
            ),
          )
          .toList(),
    );
    if (!mounted) return;
    setState(() {
      _mods = found;
      _auditResults = auditMap;
      _scanning = false;
    });
    if (widget.settingsService.settings.autoTranslate) {
      _translateInstalledMods(found);
    }
  }

  /// 后台并发将本地英文模组名与简介自动翻译为中文（带本地缓存，秒开）
  Future<void> _translateInstalledMods(List<LocalInstalledMod> list) async {
    for (final mod in list) {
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
    if (mounted) setState(() {});

    // 批量并发翻译尚未缓存的本地模组
    await Future.wait(
      list.map((mod) async {
        if (!_zhNames.containsKey(mod.folderName) && mod.name.isNotEmpty) {
          final zh = await widget.translationService.translateToZh(mod.name);
          if (mounted && zh.isNotEmpty) {
            setState(() => _zhNames[mod.folderName] = zh);
          }
        }
        if (!_zhDescs.containsKey(mod.folderName) &&
            mod.description.isNotEmpty) {
          final zhD =
              await widget.translationService.translateToZh(mod.description);
          if (mounted && zhD.isNotEmpty) {
            setState(() => _zhDescs[mod.folderName] = zhD);
          }
        }
      }),
    );
  }

  /// 从 manifest.json 的 UpdateKeys 中提取精确的 Nexus Mod 编号（如 ["Nexus:239"] -> 239）
  int _extractNexusId(Map<String, dynamic>? manifest) {
    if (manifest == null) return 0;
    final keys = manifest['UpdateKeys'];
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

  /// 一键跳转到对应原 MOD 的详情页（优先使用精确 Nexus ID，无 ID 时自动按英文名搜索匹配）
  Future<void> _jumpToOriginalMod(LocalInstalledMod mod) async {
    if (mod.nexusId > 0) {
      _pushDetail(mod.nexusId);
      return;
    }
    if (_resolvingJump.contains(mod.folderName)) return;
    setState(() => _resolvingJump.add(mod.folderName));
    final messenger = ScaffoldMessenger.of(context);
    try {
      final res = await widget.apiService.fetchMods(
        keyword: mod.name,
        count: 5,
      );
      if (!mounted) return;
      if (res.mods.isNotEmpty) {
        // 优先精确匹配名称，否则取最热门第一条
        final exact = res.mods.where(
          (m) => m.name.toLowerCase() == mod.name.toLowerCase(),
        );
        final target = exact.isNotEmpty ? exact.first : res.mods.first;
        _pushDetail(target.modId);
      } else {
        messenger.showSnackBar(
          SnackBar(content: Text('未在 N 网找到与「${mod.name}」匹配的 MOD')),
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
    final audit = _auditResults[mod.folderName];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _FindTranslationBottomSheet(
        modName: mod.name,
        displayTitle: displayTitle,
        sourceModId: mod.nexusId > 0 ? mod.nexusId : null,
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
      raw = raw.replaceAll(RegExp(r',(\s*[}\]])'), r'$1');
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
        await AndroidStorageService.shizukuDeleteMod(
          _effectiveAndroidModsDir,
          mod.folderName,
        );
      } else {
        await Directory(mod.dirPath).delete(recursive: true);
      }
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
    await _refreshAll();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已清空 $deleted 个本地模组')),
    );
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
    final visible = _mods.where((m) {
      if (_filterState == 1 && !m.enabled) return false;
      if (_filterState == 2 && m.enabled) return false;
      if (_filterState == 3) {
        final st = _auditResults[m.folderName]?.status;
        if (!m.enabled || st != LocalChineseStatus.missingChinese) return false;
      }
      if (query.isNotEmpty) {
        final zhName = _zhNames[m.folderName] ?? '';
        final zhDesc = _zhDescs[m.folderName] ?? '';
        final hay =
            '${m.name} $zhName ${m.author} ${m.folderName} ${m.description} $zhDesc ${m.nexusId}'
                .toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList();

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
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('本地模组'),
        actions: [
          IconButton(
            tooltip: '刷新状态与目录',
            onPressed: _refreshAll,
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
          if (!Platform.isAndroid)
            IconButton(
              tooltip: '切换游戏 Mods 目录',
              onPressed: _pickModsDir,
              icon: const Icon(Icons.folder_open_rounded, size: 20),
            ),
          if (canShowList && _mods.isNotEmpty)
            IconButton(
              tooltip: '一键清空全部模组',
              onPressed: _clearAllMods,
              icon: Icon(
                Icons.delete_sweep_rounded,
                size: 20,
                color: theme.colorScheme.error,
              ),
            ),
        ],
      ),
      body: !canShowList
          ? (Platform.isAndroid
              ? _buildAndroidShizukuGuide(context)
              : _buildWindowsBindGuide(context))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isAndroidShizukuReady
                                  ? Icons.bolt_rounded
                                  : Icons.folder_rounded,
                              size: 15,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                isAndroidShizukuReady
                                    ? 'Shizuku 已连接 · $modsDir'
                                    : modsDir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          hintText: '支持搜中文译名、英文原名、作者或文件夹...',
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
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: Text(
                                '全部 (${_mods.length})',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: _filterState == 0,
                              onSelected: (_) =>
                                  setState(() => _filterState = 0),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: Text(
                                '已启用 ($enabledCount)',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: _filterState == 1,
                              onSelected: (_) =>
                                  setState(() => _filterState = 1),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: Text(
                                '已禁用 ($disabledCount)',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: _filterState == 2,
                              onSelected: (_) =>
                                  setState(() => _filterState = 2),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              avatar: Icon(
                                Icons.translate_rounded,
                                size: 14,
                                color: _filterState == 3
                                    ? theme.colorScheme.onSecondaryContainer
                                    : (missingZhCount > 0
                                        ? const Color(0xFFD97706)
                                        : theme.colorScheme.outline),
                              ),
                              label: Text(
                                '缺汉化 ($missingZhCount)',
                                style: TextStyle(
                                  fontSize: 11.5,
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
                      if (missingZhCount > 0 && _filterState != 3) ...[
                        const SizedBox(height: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => setState(() => _filterState = 3),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFD97706)
                                  .withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: const Color(0xFFD97706)
                                    .withValues(alpha: 0.30),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.translate_rounded,
                                  size: 14,
                                  color: Color(0xFFB45309),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '体检发现 $missingZhCount 个已启用模组暂未检测到中文汉化，点击集中筛选并一键找汉化 →',
                                    style: const TextStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFFB45309),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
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

  Widget _buildModTile(LocalInstalledMod mod) {
    final theme = Theme.of(context);
    final autoZh = widget.settingsService.settings.autoTranslate;
    final zhName = autoZh ? _zhNames[mod.folderName] : null;
    final zhDesc = autoZh ? _zhDescs[mod.folderName] : null;
    final displayTitle =
        (zhName != null && zhName.isNotEmpty) ? zhName : mod.name;
    final displayDesc =
        (zhDesc != null && zhDesc.isNotEmpty) ? zhDesc : mod.description;
    final isJumping = _resolvingJump.contains(mod.folderName);
    final audit = _auditResults[mod.folderName];
    final isMissingZh = audit?.status == LocalChineseStatus.missingChinese;

    Color zhBadgeColor(LocalChineseStatus st) {
      switch (st) {
        case LocalChineseStatus.builtInChinese:
        case LocalChineseStatus.installedTranslationPack:
          return const Color(0xFF1B8A5A);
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
                        if (zhName != null && zhName != mod.name)
                          Text(
                            mod.name,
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
                  Text('作者: ${mod.author}',
                      style: const TextStyle(fontSize: 11.5)),
                ],
              ),
              if (audit != null &&
                  (isMissingZh ||
                      audit.status ==
                          LocalChineseStatus.installedTranslationPack)) ...[
                const SizedBox(height: 3),
                Text(
                  audit.detailHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.8,
                    color: isMissingZh
                        ? const Color(0xFFB45309)
                        : const Color(0xFF1B8A5A),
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
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (isMissingZh)
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        backgroundColor:
                            const Color(0xFFD97706).withValues(alpha: 0.16),
                        foregroundColor: const Color(0xFFB45309),
                      ),
                      onPressed: () => _openFindTranslationSheet(mod),
                      icon: const Icon(Icons.translate_rounded, size: 13.5),
                      label: const Text(
                        '找汉化',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  if (isMissingZh) const SizedBox(width: 4),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed:
                        isJumping ? null : () => _jumpToOriginalMod(mod),
                    icon: isJumping
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.open_in_new_rounded, size: 14),
                    label: Text(
                      isJumping ? '匹配中...' : '查看原 MOD',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _deleteSingleMod(mod),
                    icon: Icon(
                      Icons.delete_outline,
                      size: 14,
                      color: theme.colorScheme.error,
                    ),
                    label: Text(
                      '卸载',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: theme.colorScheme.error,
                      ),
                    ),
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
