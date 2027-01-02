import 'package:material_ui/material_ui.dart';
import '../../services/mod_config_editor_service.dart';
import '../../services/translation_service.dart';

/// 传入「集成式模组配置中心」的单个可配置 MOD 条目信息
class ConfigurableModEntry {
  const ConfigurableModEntry({
    required this.folderName,
    required this.rawName,
    required this.displayName,
    required this.version,
    required this.author,
    required this.categoryLabel,
    required this.enabled,
    required this.configRelPath,
    required this.contentJsonRelPath,
    required this.hasConfigSchema,
    required this.hasConfigBackup,
  });

  final String folderName;
  final String rawName;
  final String displayName;
  final String version;
  final String author;
  final String categoryLabel;
  final bool enabled;
  final String configRelPath;
  final String contentJsonRelPath;
  final bool hasConfigSchema;
  final bool hasConfigBackup;

  bool get hasExistingConfigFile => configRelPath.isNotEmpty;
}

/// 集成式「模组配置中心」（游戏外中文版 GMCM）：
/// - 将所有可调节配置的本地 MOD（已有 config.json + 未进游戏带 ConfigSchema）集中到统一界面；
/// - 桌面端采用左右分栏连续调节，手机端支持列表 + 详情顶部「上一个/下一个」快速切换；
/// - 支持自动中文化配置项名称/说明、首次修改自动备份、一键恢复默认以及跨多个 MOD 一次「保存全部」。
class ModConfigCenterPage extends StatefulWidget {
  const ModConfigCenterPage({
    super.key,
    required this.mods,
    required this.modsDir,
    required this.useAndroidShizuku,
    required this.translationService,
    required this.autoTranslate,
    this.initialFolderName,
  });

  final List<ConfigurableModEntry> mods;
  final String modsDir;
  final bool useAndroidShizuku;
  final TranslationService translationService;
  final bool autoTranslate;
  final String? initialFolderName;

  @override
  State<ModConfigCenterPage> createState() => _ModConfigCenterPageState();
}

class _ModConfigCenterPageState extends State<ModConfigCenterPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  final Map<String, ModConfigDocument> _loadedDocs = {};
  final Set<String> _loadingFolders = {};
  final Map<String, String> _loadErrors = {};
  final Set<String> _dirtyFolders = {};
  final Map<String, String> _zhTextCache = {};
  final Map<String, TextEditingController> _fieldTextControllers = {};

  String? _selectedFolder;
  bool _showZhLabels = true;
  bool _saving = false;
  bool _hasSavedAny = false;
  int _listFilter = 0; // 0: 全部可调, 1: 已修改未保存, 2: 未进游戏预设

  @override
  void initState() {
    super.initState();
    _showZhLabels = widget.autoTranslate;
    if (widget.initialFolderName != null &&
        widget.mods.any((m) => m.folderName == widget.initialFolderName)) {
      _selectedFolder = widget.initialFolderName;
      _ensureLoaded(widget.initialFolderName!);
    } else if (widget.mods.isNotEmpty) {
      // 宽屏默认选中第一个，窄屏先展示总列表（选定由 build 根据宽度决定，但先预加载第一项提升秒开感）
      final first = widget.mods.first.folderName;
      _ensureLoaded(first);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    for (final c in _fieldTextControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<ConfigurableModEntry> get _filteredMods {
    final q = _searchCtrl.text.trim().toLowerCase();
    return widget.mods.where((m) {
      if (_listFilter == 1 && !_dirtyFolders.contains(m.folderName)) {
        return false;
      }
      if (_listFilter == 2 && m.hasExistingConfigFile) {
        return false;
      }
      if (q.isNotEmpty) {
        final hay =
            '${m.displayName} ${m.rawName} ${m.folderName} ${m.author} ${m.categoryLabel}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  ConfigurableModEntry? _entryByFolder(String folder) {
    for (final m in widget.mods) {
      if (m.folderName == folder) return m;
    }
    return null;
  }

  TextEditingController _controllerForField(
    String folderName,
    ModConfigField field,
  ) {
    final key = '$folderName::${field.pathKey}';
    return _fieldTextControllers.putIfAbsent(
      key,
      () => TextEditingController(text: (field.value ?? '').toString()),
    );
  }

  void _resetControllersForFolder(String folderName) {
    final prefix = '$folderName::';
    final keys = _fieldTextControllers.keys
        .where((k) => k.startsWith(prefix))
        .toList();
    for (final k in keys) {
      _fieldTextControllers.remove(k)?.dispose();
    }
  }

  Future<void> _ensureLoaded(String folderName, {bool force = false}) async {
    if (!force && _loadedDocs.containsKey(folderName)) {
      if (_showZhLabels) {
        _translateDocumentLabels(_loadedDocs[folderName]!);
      }
      return;
    }
    if (_loadingFolders.contains(folderName)) return;
    final entry = _entryByFolder(folderName);
    if (entry == null) return;

    setState(() {
      _loadingFolders.add(folderName);
      _loadErrors.remove(folderName);
    });

    try {
      final doc = await ModConfigEditorService.loadModConfig(
        modsDir: widget.modsDir,
        folderName: entry.folderName,
        configRelPath: entry.configRelPath,
        contentJsonRelPath: entry.contentJsonRelPath,
        hasConfigBackup: entry.hasConfigBackup,
        useAndroidShizuku: widget.useAndroidShizuku,
      );
      if (!mounted) return;
      if (force) _resetControllersForFolder(folderName);
      setState(() {
        _loadedDocs[folderName] = doc;
        _loadingFolders.remove(folderName);
      });
      if (_showZhLabels) {
        _translateDocumentLabels(doc);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingFolders.remove(folderName);
        _loadErrors[folderName] = '读取配置失败：$e';
      });
    }
  }

  /// 后台异步翻译当前 MOD 面板里的英文配置键名、分组名与说明文字（带缓存不重复请求）
  Future<void> _translateDocumentLabels(ModConfigDocument doc) async {
    final toTranslate = <String>{};
    for (final f in doc.fields) {
      for (final raw in [f.humanLabelEn, f.section, f.description]) {
        final s = raw.trim();
        if (s.isEmpty ||
            _zhTextCache.containsKey(s) ||
            widget.translationService.isMostlyChinese(s)) {
          continue;
        }
        final cached = widget.translationService.getCached(s);
        if (cached != null && cached.isNotEmpty) {
          _zhTextCache[s] = cached;
        } else {
          toTranslate.add(s);
        }
      }
    }
    if (mounted && _zhTextCache.isNotEmpty) setState(() {});
    if (toTranslate.isEmpty) return;

    // 最多并发翻译 40 条以保证响应流畅
    final list = toTranslate.take(40).toList();
    await Future.wait(
      list.map((src) async {
        final zh = await widget.translationService.translateToZh(src);
        if (zh.isNotEmpty && zh != src) {
          _zhTextCache[src] = zh;
        }
      }),
    );
    if (mounted) setState(() {});
  }

  String _localizedLabel(String en) {
    final clean = en.trim();
    if (!_showZhLabels || clean.isEmpty) return clean;
    return _zhTextCache[clean] ?? clean;
  }

  void _markFieldChanged(
    String folderName,
    ModConfigField field,
    dynamic newValue,
  ) {
    setState(() {
      field.value = newValue;
      _dirtyFolders.add(folderName);
    });
  }

  /// 保存单个 MOD 的可视化配置到磁盘
  Future<bool> _saveSingleMod(String folderName, {bool showSnack = true}) async {
    final doc = _loadedDocs[folderName];
    if (doc == null) return false;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      final ok = await ModConfigEditorService.saveModConfig(
        modsDir: widget.modsDir,
        doc: doc,
        useAndroidShizuku: widget.useAndroidShizuku,
      );
      if (!mounted) return false;
      if (!ok) {
        throw Exception('底层写入返回失败，请检查目录或 Shizuku 权限');
      }
      setState(() {
        _loadedDocs[folderName] = ModConfigDocument(
          folderName: doc.folderName,
          targetConfigRelPath: doc.targetConfigRelPath,
          configFileExists: true,
          hasSchema: doc.hasSchema,
          hasBackup: doc.hasBackup || doc.configFileExists,
          originalRootJson: doc.originalRootJson,
          fields: doc.fields,
        );
        _dirtyFolders.remove(folderName);
        _hasSavedAny = true;
        _saving = false;
      });
      if (showSnack) {
        final entry = _entryByFolder(folderName);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '已保存「${entry?.displayName ?? folderName}」的配置（进游戏即可生效）！',
            ),
          ),
        );
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() => _saving = false);
      if (showSnack) {
        messenger.showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
      return false;
    }
  }

  /// 一键将当前所有已修改的 MOD 全部落盘保存
  Future<void> _saveAllDirtyMods() async {
    if (_dirtyFolders.isEmpty || _saving) return;
    final messenger = ScaffoldMessenger.of(context);
    final targets = _dirtyFolders.toList();
    setState(() => _saving = true);
    int okCount = 0;
    String? firstErr;
    for (final folder in targets) {
      final doc = _loadedDocs[folder];
      if (doc == null) continue;
      try {
        final ok = await ModConfigEditorService.saveModConfig(
          modsDir: widget.modsDir,
          doc: doc,
          useAndroidShizuku: widget.useAndroidShizuku,
        );
        if (ok) {
          okCount++;
          _loadedDocs[folder] = ModConfigDocument(
            folderName: doc.folderName,
            targetConfigRelPath: doc.targetConfigRelPath,
            configFileExists: true,
            hasSchema: doc.hasSchema,
            hasBackup: doc.hasBackup || doc.configFileExists,
            originalRootJson: doc.originalRootJson,
            fields: doc.fields,
          );
          _dirtyFolders.remove(folder);
          _hasSavedAny = true;
        } else {
          firstErr ??= '$folder 写入失败';
        }
      } catch (e) {
        firstErr ??= '$folder：$e';
      }
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (firstErr == null) {
      messenger.showSnackBar(
        SnackBar(content: Text('已一次性保存全部 $okCount 个 MOD 的配置，进游戏即生效！')),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(content: Text('成功保存 $okCount 个；部分失败：$firstErr')),
      );
    }
  }

  /// 将当前选中 MOD 的全部支持项重置为 ConfigSchema 默认值
  void _resetToSchemaDefaults(ModConfigDocument doc) {
    int count = 0;
    setState(() {
      for (final f in doc.fields) {
        if (f.defaultValue != null) {
          if (f.defaultValue is List) {
            f.value = List<String>.from(f.defaultValue as List);
          } else {
            f.value = f.defaultValue;
          }
          count++;
        }
      }
      if (count > 0) {
        _resetControllersForFolder(doc.folderName);
        _dirtyFolders.add(doc.folderName);
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count > 0
              ? '已将 $count 项参数重置为作者默认值，记得点击「保存」生效！'
              : '该 MOD 未声明默认值元数据，可使用「还原备份」恢复改前状态。',
        ),
      ),
    );
  }

  /// 一键还原首次修改前自动保存的原版 config.json 备份
  Future<void> _restoreOriginalBackup(ModConfigDocument doc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('还原原版配置备份'),
        content: const Text('确定恢复到星露谷NW首次修改前的原版 config.json 吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认还原'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await ModConfigEditorService.restoreBackupConfig(
      modsDir: widget.modsDir,
      doc: doc,
      useAndroidShizuku: widget.useAndroidShizuku,
    );
    if (!mounted) return;
    if (ok) {
      _dirtyFolders.remove(doc.folderName);
      _hasSavedAny = true;
      await _ensureLoaded(doc.folderName, force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已无损恢复为原版 config.json！')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到原版备份文件（可能尚未修改保存过）')),
      );
    }
  }

  Future<bool> _handleWillPop() async {
    if (_dirtyFolders.isEmpty) return true;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('尚有未保存的配置修改'),
        content: Text(
          '你修改了 ${_dirtyFolders.length} 个 MOD 的配置参数但还未保存，离开前要一并保存吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('放弃修改'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'stay'),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('全部保存并退出'),
          ),
        ],
      ),
    );
    if (action == 'save') {
      await _saveAllDirtyMods();
      return _dirtyFolders.isEmpty;
    }
    return action == 'discard';
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final isWide = width >= 760;
    final filtered = _filteredMods;

    // 宽屏状态下自动保持有一个选中项
    String? activeFolder = _selectedFolder;
    if (isWide && activeFolder == null && filtered.isNotEmpty) {
      activeFolder = filtered.first.folderName;
      _selectedFolder = activeFolder;
      if (!_loadedDocs.containsKey(activeFolder) &&
          !_loadingFolders.contains(activeFolder)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && activeFolder != null) _ensureLoaded(activeFolder);
        });
      }
    }

    return PopScope(
      canPop: _dirtyFolders.isEmpty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final canLeave = await _handleWillPop();
        if (canLeave && context.mounted) {
          Navigator.of(context).pop(_hasSavedAny);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () async {
              if (!isWide && _selectedFolder != null) {
                setState(() => _selectedFolder = null);
                return;
              }
              final canLeave = await _handleWillPop();
              if (canLeave && context.mounted) {
                Navigator.of(context).pop(_hasSavedAny);
              }
            },
          ),
          title: Text(
            !isWide && activeFolder != null
                ? (_entryByFolder(activeFolder)?.displayName ?? '模组配置')
                : '模组配置中心 (${widget.mods.length})',
          ),
          actions: [
            IconButton(
              tooltip: _showZhLabels ? '当前：中文翻译项名（点击切回英文）' : '当前：英文原键名（点击开启中文翻译）',
              onPressed: () {
                setState(() => _showZhLabels = !_showZhLabels);
                if (_showZhLabels &&
                    activeFolder != null &&
                    _loadedDocs[activeFolder] != null) {
                  _translateDocumentLabels(_loadedDocs[activeFolder]!);
                }
              },
              icon: Icon(
                Icons.translate_rounded,
                size: 20,
                color: _showZhLabels
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.outline,
              ),
            ),
            if (_dirtyFolders.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _saving ? null : _saveAllDirtyMods,
                  icon: _saving
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_rounded, size: 16),
                  label: Text(
                    '保存全部 (${_dirtyFolders.length})',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
          ],
        ),
        body: widget.mods.isEmpty
            ? _buildEmptyAllView(context)
            : (isWide
                ? Row(
                    children: [
                      SizedBox(
                        width: 300,
                        child: _buildModListPane(
                          context,
                          filtered,
                          activeFolder,
                          isWide: true,
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: activeFolder == null
                            ? const Center(child: Text('在左侧选择一个 MOD 开始调节参数'))
                            : _buildEditorPane(
                                context,
                                activeFolder,
                                filtered,
                                isWide: true,
                              ),
                      ),
                    ],
                  )
                : (activeFolder == null
                    ? _buildModListPane(
                        context,
                        filtered,
                        null,
                        isWide: false,
                      )
                    : _buildEditorPane(
                        context,
                        activeFolder,
                        filtered,
                        isWide: false,
                      ))),
      ),
    );
  }

  Widget _buildEmptyAllView(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.tune_rounded,
              size: 52,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(height: 12),
            const Text(
              '暂未发现可调节配置的本地 MOD',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              '只有带有 config.json 或 Content Patcher ConfigSchema 选项的 MOD 支持参数调节；部分 C# 插件需先启动一次游戏才会自动生成 config.json。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModListPane(
    BuildContext context,
    List<ConfigurableModEntry> filtered,
    String? activeFolder, {
    required bool isWide,
  }) {
    final theme = Theme.of(context);
    final presetCount =
        widget.mods.where((m) => !m.hasExistingConfigFile).length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: '搜索可调节配置的 MOD...',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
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
                      label: Text(
                        '全部 (${widget.mods.length})',
                        style: const TextStyle(fontSize: 11.2),
                      ),
                      selected: _listFilter == 0,
                      onSelected: (_) => setState(() => _listFilter = 0),
                    ),
                    if (_dirtyFolders.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          '待保存 (${_dirtyFolders.length})',
                          style: const TextStyle(fontSize: 11.2),
                        ),
                        selected: _listFilter == 1,
                        onSelected: (_) => setState(() => _listFilter = 1),
                      ),
                    ],
                    if (presetCount > 0) ...[
                      const SizedBox(width: 6),
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          '未进游戏可预设 ($presetCount)',
                          style: const TextStyle(fontSize: 11.2),
                        ),
                        selected: _listFilter == 2,
                        onSelected: (_) => setState(() => _listFilter = 2),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('没有符合筛选条件的 MOD'))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 20),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (ctx, idx) {
                    final m = filtered[idx];
                    final isSelected = isWide && activeFolder == m.folderName;
                    final isDirty = _dirtyFolders.contains(m.folderName);
                    final loadedCount = _loadedDocs[m.folderName]?.fields.length;

                    return Material(
                      color: isSelected
                          ? theme.colorScheme.primaryContainer
                              .withValues(alpha: 0.55)
                          : theme.cardColor,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                        side: BorderSide(
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.65),
                          width: isSelected ? 1.4 : 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          setState(() => _selectedFolder = m.folderName);
                          _ensureLoaded(m.folderName);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 9,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            m.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              color: m.enabled
                                                  ? theme.colorScheme.onSurface
                                                  : theme.colorScheme.outline,
                                            ),
                                          ),
                                        ),
                                        if (isDirty)
                                          Container(
                                            margin:
                                                const EdgeInsets.only(left: 6),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFD97706)
                                                  .withValues(alpha: 0.16),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: const Text(
                                              '未保存',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w800,
                                                color: Color(0xFFB45309),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    if (m.displayName != m.rawName)
                                      Text(
                                        m.rawName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: theme.colorScheme.outline,
                                        ),
                                      ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 5,
                                      runSpacing: 3,
                                      children: [
                                        _miniTag(
                                          m.categoryLabel,
                                          theme.colorScheme
                                              .surfaceContainerHighest,
                                          theme.colorScheme.onSurfaceVariant,
                                        ),
                                        if (!m.hasExistingConfigFile)
                                          _miniTag(
                                            '预设模式',
                                            const Color(0xFF2563EB)
                                                .withValues(alpha: 0.13),
                                            const Color(0xFF1D4ED8),
                                          )
                                        else
                                          _miniTag(
                                            'config.json',
                                            const Color(0xFF1B8A5A)
                                                .withValues(alpha: 0.13),
                                            const Color(0xFF1B8A5A),
                                          ),
                                        if (loadedCount != null)
                                          _miniTag(
                                            '$loadedCount 项',
                                            theme.colorScheme.secondaryContainer
                                                .withValues(alpha: 0.6),
                                            theme.colorScheme
                                                .onSecondaryContainer,
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              if (!isWide)
                                Icon(
                                  Icons.chevron_right_rounded,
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
    );
  }

  Widget _miniTag(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildEditorPane(
    BuildContext context,
    String folderName,
    List<ConfigurableModEntry> filtered, {
    required bool isWide,
  }) {
    final theme = Theme.of(context);
    final entry = _entryByFolder(folderName);
    final loading = _loadingFolders.contains(folderName);
    final err = _loadErrors[folderName];
    final doc = _loadedDocs[folderName];
    final isDirty = _dirtyFolders.contains(folderName);

    final curIdx = filtered.indexWhere((m) => m.folderName == folderName);
    final prevEntry = curIdx > 0 ? filtered[curIdx - 1] : null;
    final nextEntry =
        (curIdx >= 0 && curIdx + 1 < filtered.length) ? filtered[curIdx + 1] : null;

    if (loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (err != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(err, textAlign: TextAlign.center),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: () => _ensureLoaded(folderName, force: true),
                child: const Text('重试读取'),
              ),
            ],
          ),
        ),
      );
    }
    if (doc == null) {
      return const Center(child: CircularProgressIndicator());
    }

    // 按 section 归组配置项（保持原有先后顺序）
    final grouped = <String, List<ModConfigField>>{};
    for (final f in doc.fields) {
      grouped.putIfAbsent(f.section, () => []).add(f);
    }

    return Column(
      children: [
        // 顶部 MOD 头部信息 + 快捷操作条
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.35),
            border: Border(
              bottom: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry?.displayName ?? folderName,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${doc.targetConfigRelPath}  •  共 ${doc.fields.length} 个配置项'
                          '${!doc.configFileExists ? "（未进游戏预设，保存后自动生成 config.json）" : ""}',
                          style: TextStyle(
                            fontSize: 11.2,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: (_saving || (!isDirty && doc.configFileExists))
                        ? null
                        : () => _saveSingleMod(folderName),
                    icon: const Icon(Icons.save_outlined, size: 15),
                    label: Text(
                      !doc.configFileExists ? '生成并保存配置' : '保存此 MOD',
                      style: const TextStyle(fontSize: 11.8),
                    ),
                  ),
                  if (doc.hasDefaultResettable)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => _resetToSchemaDefaults(doc),
                      icon: const Icon(Icons.restart_alt_rounded, size: 15),
                      label: const Text('恢复默认', style: TextStyle(fontSize: 11.8)),
                    ),
                  if (doc.hasBackup)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => _restoreOriginalBackup(doc),
                      icon: const Icon(Icons.history_rounded, size: 15),
                      label: const Text('还原原版备份', style: TextStyle(fontSize: 11.8)),
                    ),
                  if (!isWide) ...[
                    if (prevEntry != null)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          setState(() => _selectedFolder = prevEntry.folderName);
                          _ensureLoaded(prevEntry.folderName);
                        },
                        icon: const Icon(Icons.chevron_left_rounded, size: 16),
                        label:
                            const Text('上一个', style: TextStyle(fontSize: 11.5)),
                      ),
                    if (nextEntry != null)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          setState(() => _selectedFolder = nextEntry.folderName);
                          _ensureLoaded(nextEntry.folderName);
                        },
                        icon: const Icon(Icons.chevron_right_rounded, size: 16),
                        label:
                            const Text('下一个', style: TextStyle(fontSize: 11.5)),
                      ),
                  ],
                ],
              ),
            ],
          ),
        ),
        // 配置项可视化表单区域
        Expanded(
          child: doc.fields.isEmpty
              ? const Center(
                  child: Text('该 MOD 的配置文件为空或暂无可编辑的字段。'),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                  children: grouped.entries.map((secEntry) {
                    final sectionRaw = secEntry.key;
                    final fields = secEntry.value;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (sectionRaw.isNotEmpty) ...[
                              Row(
                                children: [
                                  Icon(
                                    Icons.tune_rounded,
                                    size: 15,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      _localizedLabel(sectionRaw),
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const Divider(height: 16),
                            ],
                            for (int i = 0; i < fields.length; i++) ...[
                              if (i > 0) const Divider(height: 18),
                              _buildFieldRow(context, folderName, fields[i]),
                            ],
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildFieldRow(
    BuildContext context,
    String folderName,
    ModConfigField field,
  ) {
    final theme = Theme.of(context);
    final labelText = _localizedLabel(field.humanLabelEn);
    final descText =
        field.description.isNotEmpty ? _localizedLabel(field.description) : '';
    final showOriginalKey =
        labelText.toLowerCase() != field.keyName.toLowerCase();

    Widget titleBlock() => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              labelText,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (showOriginalKey)
              Text(
                field.keyName,
                style: TextStyle(
                  fontSize: 10.5,
                  color: theme.colorScheme.outline,
                ),
              ),
            if (descText.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                descText,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.38,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        );

    switch (field.type) {
      case ModConfigFieldType.boolean:
        return Row(
          children: [
            Expanded(child: titleBlock()),
            const SizedBox(width: 10),
            Switch(
              value: field.value == true,
              onChanged: (v) => _markFieldChanged(folderName, field, v),
            ),
          ],
        );

      case ModConfigFieldType.singleChoice:
        final options = <String>[
          if (field.allowBlank) '',
          ...field.allowedValues,
        ];
        final curVal = (field.value ?? '').toString();
        if (curVal.isNotEmpty && !options.contains(curVal)) {
          options.add(curVal);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleBlock(),
            const SizedBox(height: 8),
            if (options.length <= 5)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: options.map((opt) {
                  final selected = opt == curVal;
                  return ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      opt.isEmpty ? '（留空 / 默认）' : opt,
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: selected,
                    onSelected: (_) => _markFieldChanged(folderName, field, opt),
                  );
                }).toList(),
              )
            else
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: options.contains(curVal) ? curVal : options.first,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: options
                    .map(
                      (opt) => DropdownMenuItem<String>(
                        value: opt,
                        child: Text(
                          opt.isEmpty ? '（留空 / 默认）' : opt,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) _markFieldChanged(folderName, field, v);
                },
              ),
          ],
        );

      case ModConfigFieldType.multiChoice:
        final selectedList = (field.value is List)
            ? (field.value as List).map((e) => e.toString()).toSet()
            : <String>{};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleBlock(),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: field.allowedValues.map((opt) {
                final picked = selectedList.contains(opt);
                return FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(opt, style: const TextStyle(fontSize: 12)),
                  selected: picked,
                  onSelected: (v) {
                    final next = Set<String>.from(selectedList);
                    if (v) {
                      next.add(opt);
                    } else {
                      next.remove(opt);
                    }
                    _markFieldChanged(folderName, field, next.toList());
                  },
                );
              }).toList(),
            ),
          ],
        );

      case ModConfigFieldType.integer:
      case ModConfigFieldType.decimal:
        final isInt = field.type == ModConfigFieldType.integer;
        final ctrl = _controllerForField(folderName, field);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: titleBlock()),
            const SizedBox(width: 10),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '减少',
              onPressed: () {
                if (isInt) {
                  final cur = int.tryParse(ctrl.text.trim()) ?? 0;
                  final next = cur - 1;
                  ctrl.text = next.toString();
                  _markFieldChanged(folderName, field, next);
                } else {
                  final cur = double.tryParse(ctrl.text.trim()) ?? 0.0;
                  final next = double.parse((cur - 0.1).toStringAsFixed(2));
                  ctrl.text = next.toString();
                  _markFieldChanged(folderName, field, next);
                }
              },
              icon: const Icon(Icons.remove_circle_outline_rounded, size: 20),
            ),
            SizedBox(
              width: 78,
              child: TextField(
                controller: ctrl,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.numberWithOptions(
                  signed: true,
                  decimal: !isInt,
                ),
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  border: OutlineInputBorder(),
                ),
                onChanged: (txt) {
                  final trimmed = txt.trim();
                  if (isInt) {
                    final parsed = int.tryParse(trimmed);
                    _markFieldChanged(folderName, field, parsed ?? trimmed);
                  } else {
                    final parsed = double.tryParse(trimmed);
                    _markFieldChanged(folderName, field, parsed ?? trimmed);
                  }
                },
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '增加',
              onPressed: () {
                if (isInt) {
                  final cur = int.tryParse(ctrl.text.trim()) ?? 0;
                  final next = cur + 1;
                  ctrl.text = next.toString();
                  _markFieldChanged(folderName, field, next);
                } else {
                  final cur = double.tryParse(ctrl.text.trim()) ?? 0.0;
                  final next = double.parse((cur + 0.1).toStringAsFixed(2));
                  ctrl.text = next.toString();
                  _markFieldChanged(folderName, field, next);
                }
              },
              icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
            ),
          ],
        );

      case ModConfigFieldType.text:
        final ctrl = _controllerForField(folderName, field);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleBlock(),
            const SizedBox(height: 6),
            TextField(
              controller: ctrl,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (txt) => _markFieldChanged(folderName, field, txt),
            ),
          ],
        );

      case ModConfigFieldType.rawJson:
        final ctrl = _controllerForField(folderName, field);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleBlock(),
            const SizedBox(height: 6),
            TextField(
              controller: ctrl,
              maxLines: 5,
              minLines: 2,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
              decoration: const InputDecoration(
                isDense: true,
                helperText: '复杂结构配置（请保持合法 JSON 格式）',
                border: OutlineInputBorder(),
              ),
              onChanged: (txt) => _markFieldChanged(folderName, field, txt),
            ),
          ],
        );
    }
  }
}
