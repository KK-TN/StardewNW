import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../main.dart';
import '../../models/mod_models.dart';
import '../../services/download_manager_service.dart';
import '../../services/installed_mod_matcher.dart';
import '../../services/local_mod_health_service.dart';
import '../../services/mod_conflict_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/mod_localization_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import '../../utils/bbcode_parser.dart';
import '../theme/stardew_theme.dart';
import '../widgets/compat_badge.dart';
import 'download_manager_page.dart';
import 'nexus_webview_page.dart';
import 'windows_nexus_webview_page.dart';

/// MOD 详情页：结构化折叠排版 + 并发防乱翻中文翻译 + 文件下载全中文化 + 前置一键跳转
class ModDetailPage extends StatefulWidget {
  const ModDetailPage({
    super.key,
    required this.modId,
    this.initialMod,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.downloadManager,
  });

  final int modId;
  final NexusMod? initialMod;
  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final DownloadManagerService downloadManager;

  @override
  State<ModDetailPage> createState() => _ModDetailPageState();
}

class _ModDetailPageState extends State<ModDetailPage> {
  NexusMod? _mod;
  List<ModFile> _files = [];
  bool _loading = true;
  String? _errorMsg;

  // 结构化描述区块（原文 + 译文映射）
  List<BbcodeBlock> _rawBlocks = [];
  final Map<int, BbcodeBlock> _zhBlocks = {};
  List<String> _descImages = [];

  // 头部、前置与文件列表译文缓存
  String? _zhTitle;
  String? _zhSummary;
  List<String> _zhHighlights = [];
  final Map<int, String> _zhFileNames = {};
  final Map<int, String> _zhFileDescs = {};
  final Map<String, String> _zhReqNames = {};
  final Set<int> _preparingFileIds = {};

  // 本地已安装模组扫描快照（用于标注当前 MOD 及前置是否已安装，避免重复安装）
  LocalInstalledScanResult _localScan = const LocalInstalledScanResult(
    mods: [],
    smapiDetected: false,
    scannedDirectory: false,
  );
  bool _refreshingLocalScan = false;
  int _lastKnownInstalledCount = -1;
  int _lastKnownDownloadsCount = -1;

  bool _showOriginalLongText = false;
  bool _translatingLongText = false;
  bool _showOriginalFiles = false;
  bool _translatingFiles = false;
  bool _showOldFiles = false;
  final Set<int> _expandedFileDescIds = {};
  int _selectedDetailTab = 0; // 0: 简报与详情, 1: 文件下载, 2: 前置依赖, 3: 汉化与语言, 4: 类似推荐

  // 配套中文汉化包懒加载状态
  List<NexusMod> _zhTranslations = [];
  final Map<int, String> _zhTranslationTitles = {};
  bool _zhTransLoading = false;
  bool _zhTransLoaded = false;
  String? _zhTransError;

  // 相似 MOD 推荐懒加载状态与中文标题缓存
  List<NexusMod> _similarMods = [];
  final Map<int, String> _zhSimilarTitles = {};
  bool _similarLoading = false;
  bool _similarLoaded = false;
  String? _similarError;

  // 同步 N 网作者 MOD 点赞（Endorse）状态与本地即时赞数偏移
  bool _endorsing = false;
  int _endorseCountDelta = 0;

  @override
  void initState() {
    super.initState();
    _mod = widget.initialMod;
    widget.downloadManager.addListener(_onDownloadChanged);
    widget.settingsService.addListener(_onDownloadChanged);
    _loadAll();
    _refreshLocalInstalledScan();
  }

  @override
  void dispose() {
    widget.downloadManager.removeListener(_onDownloadChanged);
    widget.settingsService.removeListener(_onDownloadChanged);
    super.dispose();
  }

  Future<void> _refreshLocalInstalledScan({bool showFeedback = false}) async {
    if (_refreshingLocalScan) return;
    if (mounted) setState(() => _refreshingLocalScan = true);
    try {
      final scan =
          await InstalledModMatcher.scanLocalMods(widget.settingsService);
      if (!mounted) return;
      setState(() => _localScan = scan);
      if (showFeedback) {
        final mod = _mod;
        String msg = '本地模组状态已刷新（共检测到 ${scan.mods.length} 个本地模组）';
        if (mod != null && mod.requirements.isNotEmpty) {
          final installedIds = widget.settingsService.downloads
              .where((d) => d.installed && d.modId > 0)
              .map((d) => d.modId)
              .toSet();
          final pendingIds = widget.settingsService.downloads
              .where((d) => !d.installed && d.modId > 0)
              .map((d) => d.modId)
              .toSet();
          final results = mod.requirements
              .map(
                (req) => InstalledModMatcher.matchRequirement(
                  req: req,
                  localScan: scan,
                  installedDownloadModIds: installedIds,
                  downloadedPendingModIds: pendingIds,
                ),
              )
              .toList();
          final okNum = results.where((r) => r.state.isInstalled).length;
          final pendNum = results
              .where(
                (r) =>
                    r.state == RequirementInstallState.downloadedPendingInstall,
              )
              .length;
          msg = pendNum > 0
              ? '检测完成：已安装 $okNum/${results.length} 个，另有 $pendNum 个已下载待装入'
              : '检测完成：已安装 $okNum/${results.length} 个前置';
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshingLocalScan = false);
    }
  }

  void _onDownloadChanged() {
    if (!mounted) return;
    final downloads = widget.settingsService.downloads;
    final installedCount = downloads.where((d) => d.installed).length;
    final totalCount = downloads.length;
    final changed = installedCount != _lastKnownInstalledCount ||
        totalCount != _lastKnownDownloadsCount;
    _lastKnownInstalledCount = installedCount;
    _lastKnownDownloadsCount = totalCount;

    setState(() {});
    // 当下载管理刚完成下载或刚装入 SMAPI 时，自动静默同步刷新本地已装状态
    if (changed) {
      _refreshLocalInstalledScan(showFeedback: false);
    }
  }

  Future<void> _loadChineseTranslations({bool force = false}) async {
    final mod = _mod;
    if (mod == null) return;
    if (_zhTransLoading) return;
    if (_zhTransLoaded && !force) return;

    setState(() {
      _zhTransLoading = true;
      _zhTransError = null;
    });
    try {
      final list = await widget.apiService.fetchChineseTranslations(
        modName: mod.name,
        sourceModId: mod.modId,
        requiringMods: mod.requiringMods,
        limit: 15,
      );
      if (!mounted) return;
      setState(() {
        _zhTranslations = list;
        _zhTransLoaded = true;
        _zhTransLoading = false;
      });

      if (widget.settingsService.settings.autoTranslate && list.isNotEmpty) {
        final zhNames = await widget.translationService.translateBatchToZh(
          list.map((e) => e.name).toList(),
        );
        if (mounted) {
          setState(() {
            for (int i = 0; i < list.length && i < zhNames.length; i++) {
              final zh = zhNames[i];
              if (zh.isNotEmpty && zh != list[i].name) {
                _zhTranslationTitles[list[i].modId] = zh;
              }
            }
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _zhTransError = e.toString();
        _zhTransLoading = false;
      });
    }
  }

  Future<void> _loadSimilarMods({bool force = false}) async {
    final mod = _mod;
    if (mod == null) return;
    if (_similarLoading) return;
    if (_similarLoaded && !force) return;

    setState(() {
      _similarLoading = true;
      _similarError = null;
    });
    try {
      final list = await widget.apiService.fetchSimilarMods(mod, limit: 16);
      if (!mounted) return;
      setState(() {
        _similarMods = list;
        _similarLoaded = true;
        _similarLoading = false;
      });

      // 开启自动翻译时后台一次性批量翻译相似 MOD 标题（仅 1 次请求，防限流）
      if (widget.settingsService.settings.autoTranslate && list.isNotEmpty) {
        final rawNames = list.map((e) => e.name).toList();
        final zhNames =
            await widget.translationService.translateBatchToZh(rawNames);
        if (mounted) {
          setState(() {
            for (int i = 0; i < list.length && i < zhNames.length; i++) {
              final zh = zhNames[i];
              if (zh.isNotEmpty && zh != list[i].name) {
                _zhSimilarTitles[list[i].modId] = zh;
              }
            }
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _similarError = e.toString();
        _similarLoading = false;
      });
    }
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _errorMsg = null;
    });
    try {
      final results = await Future.wait([
        widget.apiService.fetchModDetail(widget.modId),
        widget.apiService.fetchModFiles(widget.modId),
      ]);
      final detail = results[0] as NexusMod?;
      final files = results[1] as List<ModFile>;

      if (!mounted) return;
      if (detail == null) {
        setState(() {
          _errorMsg = '未找到编号为 #${widget.modId} 的星露谷 MOD，请检查编号是否正确。';
          _loading = false;
        });
        return;
      }

      final blocks = BbcodeParser.parseToBlocks(detail.description);
      final images = BbcodeParser.extractImages(detail.description);
      final rawHighlights =
          BbcodeParser.extractKeyHighlights(detail.summary, detail.description);

      setState(() {
        _mod = detail;
        _files = files;
        _rawBlocks = blocks;
        _descImages = images;
        _zhHighlights = rawHighlights;
        _endorseCountDelta = 0;
        _loading = false;
      });

      if (detail.viewerEndorsed != null &&
          widget.settingsService.userProfile.isSignedIn) {
        widget.settingsService.setEndorsed(
          detail.modId,
          detail.viewerEndorsed!,
        );
      }

      widget.settingsService.recordModVisit(detail);

      if (widget.settingsService.settings.autoTranslate) {
        _runAutoTranslations(detail, rawHighlights, blocks, files);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMsg = e.toString();
        _loading = false;
      });
    }
  }

  /// 高效批量打包翻译：将标题/简报/要点/前置、全部文件列表、结构化长文分别合并为极少数批量请求，
  /// 彻底避免并发洪水打爆免费翻译接口导致大面积翻译失败。
  Future<void> _runAutoTranslations(
    NexusMod mod,
    List<String> rawHighlights,
    List<BbcodeBlock> blocks,
    List<ModFile> files, {
    bool forceRetry = false,
  }) async {
    if (forceRetry) {
      widget.translationService.resetCooldowns();
    }

    // 1. 头部基础信息打包成 1 次批量请求：标题 + 一句话简介 + 要点 + 全部前置名
    final headerInputs = <String>[
      mod.name,
      mod.summary,
      ...rawHighlights,
      ...mod.requirements.map((r) => r.modName),
    ];
    final headerResults = await widget.translationService.translateBatchToZh(
      headerInputs,
      forceRetry: forceRetry,
    );
    if (!mounted) return;

    final hLen = rawHighlights.length;
    setState(() {
      if (headerResults.isNotEmpty) _zhTitle = headerResults[0];
      if (headerResults.length > 1) _zhSummary = headerResults[1];
      if (hLen > 0 && headerResults.length >= 2 + hLen) {
        _zhHighlights = headerResults.sublist(2, 2 + hLen);
      }
      final reqOffset = 2 + hLen;
      for (int i = 0; i < mod.requirements.length; i++) {
        final idx = reqOffset + i;
        if (idx < headerResults.length) {
          final zh = headerResults[idx];
          final orig = mod.requirements[i].modName;
          if (zh.isNotEmpty && zh != orig) {
            _zhReqNames[orig] = zh;
          }
        }
      }
    });
    widget.settingsService.recordModVisit(mod, zhTitle: _zhTitle);

    // 2. 全部非历史文件列表打包成 1~2 次批量请求（名称 + 说明全翻译，不再截断前 16 个）
    final visibleFiles = files
        .where((f) => f.category.toUpperCase() != 'OLD_VERSION')
        .toList();
    final filesFuture = _translateFileList(
      visibleFiles,
      forceRetry: forceRetry,
    );

    // 3. 结构化详情长文打包批量翻译（跳过代码块，保留折叠块与列表结构）
    final longTextFuture = _translateLongTextBlocks(
      blocks,
      forceRetry: forceRetry,
    );

    await Future.wait([filesFuture, longTextFuture]);
  }

  /// 批量翻译指定文件列表的名称与说明（主文件 / 可选文件 / 历史版本均复用）
  Future<void> _translateFileList(
    List<ModFile> targetFiles, {
    bool forceRetry = false,
  }) async {
    if (targetFiles.isEmpty) return;
    if (mounted) setState(() => _translatingFiles = true);
    try {
      if (forceRetry) {
        widget.translationService.resetCooldowns();
      }
      final inputs = <String>[];
      final cleanDescs = <String>[];
      for (final f in targetFiles) {
        final desc = BbcodeParser.toReadableText(f.description);
        cleanDescs.add(desc);
        inputs.add(f.name);
        inputs.add(desc);
      }
      final results = await widget.translationService.translateBatchToZh(
        inputs,
        forceRetry: forceRetry,
      );
      if (!mounted) return;
      setState(() {
        for (int i = 0; i < targetFiles.length; i++) {
          final file = targetFiles[i];
          final nameIdx = i * 2;
          final descIdx = i * 2 + 1;
          if (nameIdx < results.length && results[nameIdx].isNotEmpty) {
            _zhFileNames[file.fileId] = results[nameIdx];
          }
          if (descIdx < results.length &&
              cleanDescs[i].isNotEmpty &&
              results[descIdx].isNotEmpty) {
            _zhFileDescs[file.fileId] = results[descIdx];
          }
        }
      });
    } finally {
      if (mounted) setState(() => _translatingFiles = false);
    }
  }

  /// 批量打包翻译详情长文的全部结构化区块（自动跳过代码块，保留折叠与列表层次）
  Future<void> _translateLongTextBlocks(
    List<BbcodeBlock> blocks, {
    bool forceRetry = false,
  }) async {
    if (blocks.isEmpty) return;
    if (mounted) setState(() => _translatingLongText = true);
    try {
      if (forceRetry) {
        widget.translationService.resetCooldowns();
      }
      // 收集全部待翻文本并记录对应位置，统一打包成极少数批量 POST 请求
      final textsToTranslate = <String>[];
      final blockMap = <({int blockIdx, String kind, int itemIdx})>[];

      for (int i = 0; i < blocks.length; i++) {
        final b = blocks[i];
        if (b.type == BbcodeBlockType.code) {
          _zhBlocks[i] = b;
          continue;
        }
        if (b.type == BbcodeBlockType.spoiler) {
          if (b.title != null && b.title!.trim().isNotEmpty) {
            blockMap.add((blockIdx: i, kind: 'spoiler_title', itemIdx: 0));
            textsToTranslate.add(b.title!);
          }
          blockMap.add((blockIdx: i, kind: 'spoiler_body', itemIdx: 0));
          textsToTranslate.add(b.content);
          continue;
        }
        if (b.type == BbcodeBlockType.bulletList) {
          for (int k = 0; k < b.items.length; k++) {
            blockMap.add((blockIdx: i, kind: 'bullet', itemIdx: k));
            textsToTranslate.add(b.items[k]);
          }
          continue;
        }
        blockMap.add((blockIdx: i, kind: 'content', itemIdx: 0));
        textsToTranslate.add(b.content);
      }

      if (textsToTranslate.isEmpty) return;

      final translated = await widget.translationService.translateBatchToZh(
        textsToTranslate,
        forceRetry: forceRetry,
      );
      if (!mounted) return;

      final spoilerTitles = <int, String>{};
      final spoilerBodies = <int, String>{};
      final bulletItems = <int, List<String>>{};
      final plainContents = <int, String>{};

      for (int idx = 0; idx < blockMap.length && idx < translated.length; idx++) {
        final meta = blockMap[idx];
        final tr = translated[idx];
        switch (meta.kind) {
          case 'spoiler_title':
            spoilerTitles[meta.blockIdx] = tr;
            break;
          case 'spoiler_body':
            spoilerBodies[meta.blockIdx] = tr;
            break;
          case 'bullet':
            bulletItems
                .putIfAbsent(
                  meta.blockIdx,
                  () => List<String>.from(blocks[meta.blockIdx].items),
                )[meta.itemIdx] = tr;
            break;
          case 'content':
            plainContents[meta.blockIdx] = tr;
            break;
        }
      }

      setState(() {
        for (int i = 0; i < blocks.length; i++) {
          final b = blocks[i];
          if (b.type == BbcodeBlockType.code) {
            _zhBlocks[i] = b;
          } else if (b.type == BbcodeBlockType.spoiler) {
            _zhBlocks[i] = BbcodeBlock(
              type: BbcodeBlockType.spoiler,
              title: spoilerTitles[i] ?? b.title ?? '折叠内容（点击展开）',
              content: spoilerBodies[i] ?? b.content,
            );
          } else if (b.type == BbcodeBlockType.bulletList) {
            final items = bulletItems[i] ?? b.items;
            _zhBlocks[i] = BbcodeBlock(
              type: BbcodeBlockType.bulletList,
              content: items.join('\n'),
              items: items,
            );
          } else {
            _zhBlocks[i] = BbcodeBlock(
              type: b.type,
              content: plainContents[i] ?? b.content,
            );
          }
        }
      });
    } finally {
      if (mounted) setState(() => _translatingLongText = false);
    }
  }

  /// 使用全局根导航打开下载管理，确保原详情页返回关闭后，浮在底部的「查看进度」按钮依然可点击跳转
  void _openDownloadManager() {
    final nav = rootNavigatorKey.currentState ??
        (mounted ? Navigator.maybeOf(context) : null);
    if (nav == null) return;
    nav
        .push(
      MaterialPageRoute(
        builder: (_) => DownloadManagerPage(
          downloadManager: widget.downloadManager,
          settingsService: widget.settingsService,
          installerService: widget.installerService,
          onOpenModDetail: (targetModId) {
            final innerNav = rootNavigatorKey.currentState;
            innerNav?.push(
              MaterialPageRoute(
                builder: (_) => ModDetailPage(
                  modId: targetModId,
                  settingsService: widget.settingsService,
                  apiService: widget.apiService,
                  compatService: widget.compatService,
                  translationService: widget.translationService,
                  installerService: widget.installerService,
                  downloadManager: widget.downloadManager,
                ),
              ),
            );
          },
        ),
      ),
    )
        .then((_) {
      if (mounted) _refreshLocalInstalledScan(showFeedback: false);
    });
  }

  /// 检测当前 MOD 与本地已安装模组之间的全部冲突
  List<ModConflictHit> _detectCurrentModConflicts(
    NexusMod mod,
    SmapiCompatibility compat,
  ) {
    return ModConflictService.detectConflicts(
      targetMod: mod,
      localScan: _localScan,
      installedDownloads: widget.settingsService.downloads,
      compat: compat,
    );
  }

  /// 弹出「检测到与已安装 MOD 冲突」强力把关弹窗，返回用户是否确认继续下载
  Future<bool> _confirmDownloadWithConflicts(
    List<ModConflictHit> activeConflicts,
  ) async {
    final hasHigh = activeConflicts
        .any((c) => c.severity == ModConflictSeverity.high);
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Row(
            children: [
              Icon(
                hasHigh
                    ? Icons.error_outline_rounded
                    : Icons.warning_amber_rounded,
                color: hasHigh ? const Color(0xFFC62828) : const Color(0xFFD97706),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '检测到 ${activeConflicts.length} 项 MOD 冲突',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360, maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前要下载的 MOD 与你本地已安装的以下模组存在冲突：',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...activeConflicts.map((hit) {
                    final isHigh = hit.severity == ModConflictSeverity.high;
                    final accent = isHigh
                        ? const Color(0xFFC62828)
                        : const Color(0xFFD97706);
                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.30),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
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
                                  color: accent,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  hit.severity.label,
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              Text(
                                hit.conflictingModName,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (hit.conflictingVersion != null)
                                Text(
                                  'v${hit.conflictingVersion}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.outline,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${hit.sourceLabel}：${hit.reason}',
                            style: const TextStyle(fontSize: 12, height: 1.4),
                          ),
                          if (hit.rawEvidence != null &&
                              hit.rawEvidence!.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              '依据：${hit.rawEvidence}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                height: 1.35,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 4),
                  Text(
                    '建议先在「本地模组」中禁用或卸载上述冲突模组，避免游戏启动红字报错或贴图覆盖错乱。',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: theme.colorScheme.outline,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消下载'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('已知晓，仍要下载'),
            ),
          ],
        );
      },
    );
    return proceed == true;
  }

  Future<void> _handleDownload(ModFile file) async {
    final mod = _mod;
    if (mod == null) return;
    final compat = widget.compatService.lookupForMod(mod);

    // 0. 下载前自动检索本地已安装 MOD 冲突：若有活跃冲突则明确提醒并让用户确认
    if (!_localScan.scannedDirectory && !_refreshingLocalScan) {
      await _refreshLocalInstalledScan(showFeedback: false);
      if (!mounted) return;
    }
    final activeConflicts = _detectCurrentModConflicts(mod, compat)
        .where((c) => !c.isCurrentlyDisabled)
        .toList();
    if (activeConflicts.isNotEmpty) {
      final proceed = await _confirmDownloadWithConflicts(activeConflicts);
      if (!proceed || !mounted) return;
    }

    // 手机端下载「仅限 PC 端」模组前给出贴心防踩坑提醒
    if (Platform.isAndroid &&
        compat.platformSupport == ModPlatformSupport.pcOnly) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('手机端不兼容提醒')),
            ],
          ),
          content: Text(
            '该 MOD 被标记为「仅限 PC 端」：\n\n${compat.platformReason}\n\n强行装入 SMAPI 手机版大概率会报错或无法加载，确定仍要继续下载吗？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消下载'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仍要下载'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    final settings = widget.settingsService.settings;
    final displayTitle = _zhTitle ?? mod.name;

    // 1. Premium 会员模式：直接走 API 直链进入后台队列
    if (settings.isPremiumAccount && settings.nexusApiKey.isNotEmpty) {
      try {
        widget.downloadManager
            .enqueuePremiumDownload(
          mod: mod,
          file: file,
          displayModName: displayTitle,
        )
            .catchError((e) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.toString())),
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已开始高速下载：${_zhFileNames[file.fileId] ?? file.name}'),
            action: SnackBarAction(
              label: '查看进度',
              onPressed: _openDownloadManager,
            ),
          ),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
      return;
    }

    // 2. 移动端：通过 Overlay 真正挂载 1x1 隐藏 WebView（同指纹+同 Cookie）后台拿直链
    if (NexusWebViewPage.isSupportedPlatform) {
      setState(() => _preparingFileIds.add(file.fileId));
      NexusWebViewResult silentRes = const NexusWebViewResult();
      try {
        silentRes = await NexusWebViewPage.trySilentFetchDownloadUrl(
          context: context,
          modId: mod.modId,
          fileId: file.fileId,
        );
      } finally {
        if (mounted) setState(() => _preparingFileIds.remove(file.fileId));
      }

      if (silentRes.interceptedDownloadUrl != null &&
          silentRes.interceptedDownloadUrl!.isNotEmpty) {
        widget.downloadManager.enqueueDirectUrlDownload(
          mod: mod,
          file: file,
          downloadUrl: silentRes.interceptedDownloadUrl!,
          displayModName: displayTitle,
          cookieHeader: silentRes.cookieHeader,
          userAgent: silentRes.userAgent,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已直接开始下载：${_zhFileNames[file.fileId] ?? file.name}'),
            action: SnackBarAction(
              label: '查看进度',
              onPressed: _openDownloadManager,
            ),
          ),
        );
        return;
      }

      // 仅当未登录、遇真人验证或超时等异常时才弹出小窗，并标明真实原因
      if (!mounted) return;
      final reasonTip = switch (silentRes.failureReason) {
        'cf_challenge' => '请完成真人验证',
        'not_logged_in' => '请先登录 N 网',
        'timeout' => '网络较慢，手动确认下载',
        'http_429' => '请求过快，请手动确认',
        _ => 'N网手动确认下载',
      };
      final res = await showModalBottomSheet<NexusWebViewResult>(
        context: context,
        isScrollControlled: true,
        enableDrag: false,
        useSafeArea: true,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (ctx) => SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.78,
          child: NexusWebViewPage(
            mode: NexusWebViewMode.downloadIntercept,
            initialUrl: mod.fileDownloadPageUrl(file.fileId),
            title: '$reasonTip · ${_zhFileNames[file.fileId] ?? file.name}',
            fileId: file.fileId,
          ),
        ),
      );
      final interceptedUrl = res?.interceptedDownloadUrl;
      if (interceptedUrl != null && interceptedUrl.isNotEmpty) {
        widget.downloadManager.enqueueDirectUrlDownload(
          mod: mod,
          file: file,
          downloadUrl: interceptedUrl,
          displayModName: displayTitle,
          cookieHeader: res?.cookieHeader,
          userAgent: res?.userAgent,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已开始下载：${_zhFileNames[file.fileId] ?? file.name}'),
            action: SnackBarAction(
              label: '查看进度',
              onPressed: _openDownloadManager,
            ),
          ),
        );
      }
      return;
    }

    // 3. Windows 桌面端：与 Android 端完全同步 —— 默认 0 弹窗后台静默直连拿直链，仅未登录或遇真人验证才弹窗
    if (Platform.isWindows) {
      setState(() => _preparingFileIds.add(file.fileId));
      NexusWebViewResult silentRes = const NexusWebViewResult();
      try {
        silentRes = await WindowsNexusWebViewPage.trySilentFetchDownloadUrl(
          context: context,
          modId: mod.modId,
          fileId: file.fileId,
        );
      } finally {
        if (mounted) setState(() => _preparingFileIds.remove(file.fileId));
      }

      if (silentRes.interceptedDownloadUrl != null &&
          silentRes.interceptedDownloadUrl!.isNotEmpty) {
        widget.downloadManager.enqueueDirectUrlDownload(
          mod: mod,
          file: file,
          downloadUrl: silentRes.interceptedDownloadUrl!,
          displayModName: displayTitle,
          cookieHeader: silentRes.cookieHeader,
          userAgent: silentRes.userAgent,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已直接开始下载：${_zhFileNames[file.fileId] ?? file.name}'),
            action: SnackBarAction(
              label: '查看进度',
              onPressed: _openDownloadManager,
            ),
          ),
        );
        return;
      }

      if (!mounted) return;
      final reasonTip = switch (silentRes.failureReason) {
        'cf_challenge' => '请完成真人验证',
        'not_logged_in' => '请先登录 N 网',
        'timeout' => '网络较慢，手动确认下载',
        'http_429' => '请求过快，请手动确认',
        _ => 'N网手动确认下载',
      };
      final res = await Navigator.of(context).push<NexusWebViewResult>(
        MaterialPageRoute(
          builder: (_) => WindowsNexusWebViewPage(
            mode: NexusWebViewMode.downloadIntercept,
            initialUrl: mod.fileDownloadPageUrl(file.fileId),
            title: '$reasonTip · ${_zhFileNames[file.fileId] ?? file.name}',
            fileId: file.fileId,
          ),
        ),
      );
      final interceptedUrl = res?.interceptedDownloadUrl;
      if (interceptedUrl != null && interceptedUrl.isNotEmpty) {
        widget.downloadManager.enqueueDirectUrlDownload(
          mod: mod,
          file: file,
          downloadUrl: interceptedUrl,
          displayModName: displayTitle,
          cookieHeader: res?.cookieHeader,
          userAgent: res?.userAgent,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已开始下载：${_zhFileNames[file.fileId] ?? file.name}'),
            action: SnackBarAction(
              label: '查看进度',
              onPressed: _openDownloadManager,
            ),
          ),
        );
      }
      return;
    }

    // 4. 其他桌面端回退打开浏览器精准下载页
    final ok = await widget.installerService.openFreeDownloadPage(mod, file);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '已打开 N 网下载页，点击 Slow Download 即可下载。'
              : '无法打开浏览器，请手动访问：${mod.nexusFilesPageUrl}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mod = _mod;
    final compat = mod != null
        ? widget.compatService.lookupForMod(mod)
        : widget.compatService.lookup(widget.modId);
    final isFav = widget.settingsService.isFavorite(widget.modId);
    final isPremium = widget.settingsService.settings.isPremiumAccount;

    return Scaffold(
      appBar: AppBar(
        title: Text(mod != null ? 'MOD #${mod.modId}' : '加载中...'),
        actions: [
          if (mod != null) ...[
            IconButton(
              tooltip: isFav ? '取消收藏' : '加入收藏',
              icon: Icon(
                isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                color: isFav ? Colors.redAccent : null,
                size: 20,
              ),
              onPressed: () async {
                await widget.settingsService.toggleFavorite(mod);
                if (mounted) setState(() {});
              },
            ),
            IconButton(
              tooltip: '在浏览器打开 N 网原页',
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
              onPressed: () => launchUrl(
                Uri.parse(mod.nexusPageUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ],
        ],
      ),
      body: _loading && mod == null
          ? const Center(child: CircularProgressIndicator())
          : _errorMsg != null && mod == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_errorMsg!, textAlign: TextAlign.center),
                        const SizedBox(height: 10),
                        FilledButton(
                          onPressed: _loadAll,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : _buildDetailBody(context, mod!, compat, isPremium),
    );
  }

  Widget _buildDetailBody(
    BuildContext context,
    NexusMod mod,
    SmapiCompatibility compat,
    bool isPremium,
  ) {
    final theme = Theme.of(context);
    final mainFiles = _files
        .where((f) => f.category.toUpperCase() != 'OLD_VERSION')
        .toList();
    final oldFiles = _files
        .where((f) => f.category.toUpperCase() == 'OLD_VERSION')
        .toList();

    final isDesktopWide = MediaQuery.of(context).size.width >= 760;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1020),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 28),
          children: [
            // 1. 头部卡片：桌面宽屏采用左图右文紧凑横幅（绝不霸屏），手机端保持紧凑竖排
            _buildHeaderCard(context, mod, compat, isDesktopWide),
            const SizedBox(height: 8),

            // 2. 紧凑方框选项卡切换栏（简报与详情 / 文件 / 前置 / 汉化 / 类似）
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildDetailTabBox(0, Icons.article_outlined, '简报与详情'),
                  const SizedBox(width: 6),
                  _buildDetailTabBox(
                    1,
                    Icons.download_rounded,
                    '文件 (${mainFiles.length})',
                  ),
                  const SizedBox(width: 6),
                  _buildDetailTabBox(
                    2,
                    Icons.account_tree_outlined,
                    '前置 (${mod.requirements.length})',
                  ),
                  const SizedBox(width: 6),
                  _buildDetailTabBox(
                    3,
                    Icons.translate_rounded,
                    _zhTransLoaded ? '汉化 (${_zhTranslations.length})' : '汉化',
                  ),
                  const SizedBox(width: 6),
                  _buildDetailTabBox(
                    4,
                    Icons.hub_outlined,
                    _similarLoaded ? '类似 (${_similarMods.length})' : '类似',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),

            // 3. 选项卡内容区
            if (_selectedDetailTab == 0) ...[
              // 简报卡片
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.auto_awesome_rounded,
                              color: theme.colorScheme.primary, size: 17),
                          const SizedBox(width: 6),
                          const Text(
                            '中文简报',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _zhSummary ?? mod.summary,
                        style: const TextStyle(fontSize: 13, height: 1.5),
                      ),
                      if (_zhHighlights.isNotEmpty) ...[
                        const Divider(height: 16),
                        ..._zhHighlights.map(
                          (item) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '• ',
                                  style: TextStyle(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    item,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      height: 1.4,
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
              ),
              const SizedBox(height: 8),
              // 结构化详细介绍卡片（带真正可折叠块、章节标题、等宽代码块）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.subject_rounded,
                              color: theme.colorScheme.primary, size: 17),
                          const SizedBox(width: 6),
                          const Text(
                            '详细介绍',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '重新翻译介绍',
                            visualDensity: VisualDensity.compact,
                            icon: _translatingLongText
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.translate_rounded, size: 17),
                            onPressed: _translatingLongText
                                ? null
                                : () {
                                    setState(
                                      () => _showOriginalLongText = false,
                                    );
                                    _runAutoTranslations(
                                      mod,
                                      BbcodeParser.extractKeyHighlights(
                                        mod.summary,
                                        mod.description,
                                      ),
                                      _rawBlocks,
                                      _files,
                                      forceRetry: true,
                                    );
                                  },
                          ),
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text('中文', style: TextStyle(fontSize: 11.5)),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text('原文', style: TextStyle(fontSize: 11.5)),
                              ),
                            ],
                            selected: {_showOriginalLongText},
                            onSelectionChanged: (s) {
                              final wantOriginal = s.first;
                              setState(
                                () => _showOriginalLongText = wantOriginal,
                              );
                              if (!wantOriginal &&
                                  _zhBlocks.isEmpty &&
                                  _rawBlocks.isNotEmpty &&
                                  !_translatingLongText) {
                                _translateLongTextBlocks(_rawBlocks);
                              }
                            },
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                      if (_translatingLongText && !_showOriginalLongText) ...[
                        const SizedBox(height: 6),
                        const LinearProgressIndicator(minHeight: 2),
                      ],
                      const SizedBox(height: 10),
                      if (_rawBlocks.isEmpty)
                        Text(
                          _zhSummary ?? mod.summary,
                          style: const TextStyle(fontSize: 13, height: 1.5),
                        )
                      else
                        ...List.generate(_rawBlocks.length, (i) {
                          final block = _showOriginalLongText
                              ? _rawBlocks[i]
                              : (_zhBlocks[i] ?? _rawBlocks[i]);
                          return _buildStructuredBlock(context, block);
                        }),
                      if (_descImages.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          '预览图',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 136,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: _descImages.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 8),
                            itemBuilder: (_, i) => ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: CachedNetworkImage(
                                imageUrl: _descImages[i],
                                height: 136,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ] else if (_selectedDetailTab == 1) ...[
              // 文件下载选项卡（已中文化 + 移除技术黑话标签）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.download_rounded,
                              color: theme.colorScheme.primary, size: 17),
                          const SizedBox(width: 6),
                          const Text(
                            '可下载文件列表',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          if (isPremium) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.amber.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '会员直连',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.orange.shade900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          IconButton(
                            tooltip: '重新翻译文件列表',
                            visualDensity: VisualDensity.compact,
                            icon: _translatingFiles
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.translate_rounded, size: 17),
                            onPressed: _translatingFiles
                                ? null
                                : () {
                                    setState(() => _showOriginalFiles = false);
                                    _translateFileList(
                                      _showOldFiles
                                          ? [...mainFiles, ...oldFiles]
                                          : mainFiles,
                                      forceRetry: true,
                                    );
                                  },
                          ),
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text('中文', style: TextStyle(fontSize: 11)),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text('原文', style: TextStyle(fontSize: 11)),
                              ),
                            ],
                            selected: {_showOriginalFiles},
                            onSelectionChanged: (s) {
                              final wantOriginal = s.first;
                              setState(() => _showOriginalFiles = wantOriginal);
                              if (!wantOriginal && !_translatingFiles) {
                                final missing = (_showOldFiles
                                        ? [...mainFiles, ...oldFiles]
                                        : mainFiles)
                                    .where((f) => !_zhFileNames.containsKey(f.fileId))
                                    .toList();
                                if (missing.isNotEmpty) {
                                  _translateFileList(missing);
                                }
                              }
                            },
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                      if (_translatingFiles && !_showOriginalFiles) ...[
                        const SizedBox(height: 6),
                        const LinearProgressIndicator(minHeight: 2),
                      ],
                      if (mainFiles.length > 1) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer
                                .withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.tips_and_updates_outlined,
                                size: 14,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '选版提示：优先下载带「主文件·推荐」标签的版本；「可选文件」为扩展/农场/画风变体，请按中文说明按需加装（同名风格或农场地图一般只需任选其一）。',
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.4,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      if (_loading && _files.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      else if (mainFiles.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text('暂无可用主文件，请点击右上角在 N 网原页查看。'),
                        )
                      else
                        ...() {
                          final primaryFileId = mainFiles
                              .where(
                                (f) =>
                                    f.isPrimary ||
                                    f.category.toUpperCase() == 'MAIN',
                              )
                              .map((f) => f.fileId)
                              .firstOrNull;
                          return mainFiles.map(
                            (f) => _buildFileRow(
                              f,
                              isRecommended: f.fileId == primaryFileId,
                            ),
                          );
                        }(),
                      if (oldFiles.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        TextButton.icon(
                          onPressed: () {
                            final nextShow = !_showOldFiles;
                            setState(() => _showOldFiles = nextShow);
                            if (nextShow && !_showOriginalFiles) {
                              final untranslatedOld = oldFiles
                                  .where(
                                    (f) => !_zhFileNames.containsKey(f.fileId),
                                  )
                                  .toList();
                              if (untranslatedOld.isNotEmpty) {
                                _translateFileList(untranslatedOld);
                              }
                            }
                          },
                          icon: Icon(
                            _showOldFiles
                                ? Icons.expand_less
                                : Icons.expand_more,
                            size: 18,
                          ),
                          label: Text(
                            _showOldFiles
                                ? '收起历史版本（${oldFiles.length}）'
                                : '展开历史版本（${oldFiles.length}）',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        if (_showOldFiles)
                          ...oldFiles.map(
                            (f) => _buildFileRow(f, isRecommended: false),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ] else if (_selectedDetailTab == 2) ...[
              // 前置依赖选项卡
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _buildRequirementsSection(context, theme, mod),
                ),
              ),
            ] else if (_selectedDetailTab == 3) ...[
              // 语言与配套汉化选项卡
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _buildLocalizationSection(context, theme, mod),
                ),
              ),
            ] else ...[
              // 类似 MOD 推荐选项卡（紧凑左图右文列表，点击后进入对应详情页查看更多）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _buildSimilarSection(context, theme, mod),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 渲染「语言与配套汉化」选项卡：展示支持语言清单、本地实测汉化结果、文件内中文包提示与 N 网配套汉化包一键直达
  Widget _buildLocalizationSection(
    BuildContext context,
    ThemeData theme,
    NexusMod mod,
  ) {
    final langInfo = ModLocalizationService.analyzeRemoteMod(
      mod,
      files: _files,
    );

    // 如果本机已安装了这个 MOD，同时做一次实锤本地目录汉化体检
    LocalModAuditResult? localAudit;
    if (_localScan.mods.isNotEmpty) {
      final auditMap = ModLocalizationService.auditInstalledMods(
        _localScan.mods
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
      );
      final targetNorm = mod.name
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
      for (final m in _localScan.mods) {
        final mNorm = m.name
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
        if ((m.nexusId > 0 && m.nexusId == mod.modId) ||
            (mNorm.isNotEmpty && mNorm == targetNorm)) {
          localAudit = auditMap[m.folderName];
          break;
        }
      }
    }

    final installedIds = widget.settingsService.downloads
        .where((d) => d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();

    final statusColor = switch (langInfo.support) {
      RemoteChineseSupport.builtInChinese => const Color(0xFF1B8A5A),
      RemoteChineseSupport.noTextNeeded => theme.colorScheme.outline,
      RemoteChineseSupport.missingChinese => const Color(0xFFD97706),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.translate_rounded,
              color: theme.colorScheme.primary,
              size: 17,
            ),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                '支持语言与配套汉化',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              tooltip: '重新检索 N 网汉化包',
              visualDensity: VisualDensity.compact,
              icon: _zhTransLoading
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 17),
              onPressed: _zhTransLoading
                  ? null
                  : () => _loadChineseTranslations(force: true),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // 1. N 网语言全景概览卡片
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: statusColor.withValues(alpha: 0.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      langInfo.support.label,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      langInfo.supportedLanguagesZh.isNotEmpty
                          ? 'N网标注语言（${langInfo.supportedLanguagesZh.length} 种）'
                          : 'N网作者未填写语言标签',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              if (langInfo.supportedLanguagesZh.isNotEmpty) ...[
                const SizedBox(height: 7),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: langInfo.supportedLanguagesZh.map((lang) {
                    final isZh = lang == '中文';
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isZh
                            ? const Color(0xFF1B8A5A).withValues(alpha: 0.16)
                            : theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        lang,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isZh ? FontWeight.w700 : FontWeight.w500,
                          color: isZh ? const Color(0xFF1B8A5A) : null,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                langInfo.summaryHint,
                style: TextStyle(
                  fontSize: 11.8,
                  height: 1.4,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (localAudit != null) ...[
                const Divider(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      localAudit.status == LocalChineseStatus.missingChinese
                          ? Icons.warning_amber_rounded
                          : Icons.verified_rounded,
                      size: 15,
                      color:
                          localAudit.status == LocalChineseStatus.missingChinese
                              ? const Color(0xFFD97706)
                              : const Color(0xFF1B8A5A),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '本机已装实测：${localAudit.detailHint}',
                        style: const TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w600,
                          height: 1.38,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        // 2. 若本 MOD 文件页自带中文补丁文件，直接引导去文件页下载
        if (langInfo.chineseFiles.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF1B8A5A).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: const Color(0xFF1B8A5A).withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.folder_zip_outlined,
                  size: 17,
                  color: Color(0xFF1B8A5A),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '本 MOD 的「文件」页已包含中文补丁：${langInfo.chineseFiles.map((f) => f.name).take(2).join('、')}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedDetailTab = 1),
                  child: const Text('去下载'),
                ),
              ],
            ),
          ),
        ],

        // 3. N 网配套中文汉化包列表
        if (!langInfo.isTranslationPackItself) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Text(
                'N 网社区配套中文汉化包',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 6),
              if (_zhTransLoaded)
                Text(
                  '(${_zhTranslations.length})',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.outline,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (_zhTransLoading && _zhTranslations.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.4),
                    SizedBox(height: 8),
                    Text(
                      '正在检索 N 网配套中文汉化包...',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            )
          else if (_zhTransError != null && _zhTranslations.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '检索汉化包失败：$_zhTransError',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () => _loadChineseTranslations(force: true),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          else if (_zhTranslations.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                langInfo.support == RemoteChineseSupport.builtInChinese
                    ? '该 MOD 本体已支持中文，通常无需额外安装独立汉化包。'
                    : '暂未在 N 网搜到以该名称命名的独立中文汉化包（可能已内置中文、或由中文社区在 B站/贴吧/小黑盒 单独发布）。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _zhTranslations.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, idx) {
                final item = _zhTranslations[idx];
                final zhTitle = _zhTranslationTitles[item.modId];
                final showZh = zhTitle != null && zhTitle.isNotEmpty;
                final isInstalled = InstalledModMatcher.matchRequirement(
                  req: ModRequirement(
                    modId: item.modId,
                    modName: item.name,
                    notes: '',
                    url: '',
                    externalRequirement: false,
                  ),
                  localScan: _localScan,
                  installedDownloadModIds: installedIds,
                ).state.isInstalled;

                return Material(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(9),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ModDetailPage(
                            modId: item.modId,
                            initialMod: item,
                            settingsService: widget.settingsService,
                            apiService: widget.apiService,
                            compatService: widget.compatService,
                            translationService: widget.translationService,
                            installerService: widget.installerService,
                            downloadManager: widget.downloadManager,
                          ),
                        ),
                      );
                      _refreshLocalInstalledScan();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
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
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        showZh ? zhTitle : item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (isInstalled) ...[
                                      const SizedBox(width: 5),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF1B8A5A)
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          '已装',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF1B8A5A),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                if (showZh && zhTitle != item.name)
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
                                    color: theme.colorScheme.onSurfaceVariant,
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
        ],
      ],
    );
  }

  /// 渲染「类似 MOD」紧凑列表（左缩略小图 + 右标题与核心信息，点进去再看更多）
  Widget _buildSimilarSection(
    BuildContext context,
    ThemeData theme,
    NexusMod mod,
  ) {
    final keywords = NexusApiService.extractSimilarityKeywords(mod.name);
    final installedIds = widget.settingsService.downloads
        .where((d) => d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.hub_outlined,
              color: theme.colorScheme.primary,
              size: 17,
            ),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                '类似 MOD 推荐',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (keywords.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '主题: ${keywords.join(' / ')}',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            IconButton(
              tooltip: '重新搜索相似 MOD',
              visualDensity: VisualDensity.compact,
              icon: _similarLoading
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 17),
              onPressed: _similarLoading
                  ? null
                  : () => _loadSimilarMods(force: true),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (_similarLoading && _similarMods.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(strokeWidth: 2.5),
                  SizedBox(height: 10),
                  Text('正在为你自动匹配相似 MOD...', style: TextStyle(fontSize: 12)),
                ],
              ),
            ),
          )
        else if (_similarError != null && _similarMods.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '搜索相似 MOD 失败：$_similarError',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.tonal(
                    onPressed: () => _loadSimilarMods(force: true),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          )
        else if (_similarMods.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: Text('暂未找到高度相似的其他 MOD', style: TextStyle(fontSize: 12.5)),
            ),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _similarMods.length,
            separatorBuilder: (_, _) => const SizedBox(height: 7),
            itemBuilder: (ctx, idx) {
              final item = _similarMods[idx];
              final compat = widget.compatService.lookupForMod(item);
              final zhName = widget.settingsService.settings.autoTranslate
                  ? _zhSimilarTitles[item.modId]
                  : null;
              final displayTitle =
                  (zhName != null && zhName.isNotEmpty) ? zhName : item.name;
              final selfState = InstalledModMatcher.matchRequirement(
                req: ModRequirement(
                  modId: item.modId,
                  modName: item.name,
                  notes: '',
                  url: '',
                  externalRequirement: false,
                ),
                localScan: _localScan,
                installedDownloadModIds: installedIds,
              ).state;

              return Material(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ModDetailPage(
                          modId: item.modId,
                          initialMod: item,
                          settingsService: widget.settingsService,
                          apiService: widget.apiService,
                          compatService: widget.compatService,
                          translationService: widget.translationService,
                          installerService: widget.installerService,
                          downloadManager: widget.downloadManager,
                        ),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // 左侧略缩小图（16:10 比例，清爽不占屏）
                        ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: SizedBox(
                            width: 88,
                            height: 56,
                            child: item.pictureUrl.isNotEmpty
                                ? CachedNetworkImage(
                                    imageUrl: item.pictureUrl,
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) => Container(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      child: const Icon(
                                        Icons.image_outlined,
                                        size: 18,
                                      ),
                                    ),
                                    errorWidget: (_, _, _) => Container(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      child: const Icon(
                                        Icons.broken_image_outlined,
                                        size: 18,
                                      ),
                                    ),
                                  )
                                : Container(
                                    color: theme
                                        .colorScheme.surfaceContainerHighest,
                                    child: const Icon(
                                      Icons.extension_outlined,
                                      size: 20,
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        // 右侧精简标题 + 核心信息（点进去再看更多）
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      displayTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (selfState.isInstalled) ...[
                                    const SizedBox(width: 5),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1B8A5A)
                                            .withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: const Text(
                                        '已装',
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF1B8A5A),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 4,
                                runSpacing: 3,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  CompatBadge(compat: compat, compact: true),
                                  PlatformSupportBadge(
                                    compat: compat,
                                    compact: true,
                                  ),
                                  if (item.categoryName.isNotEmpty)
                                    Text(
                                      ModCategoryGroup.translateRawCategory(
                                        item.categoryName,
                                      ),
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: theme.colorScheme.outline,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${item.author}  ·  👍 ${StardewTheme.formatCount(item.endorsements)}  ·  ⬇️ ${StardewTheme.formatCount(item.downloads)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: theme.colorScheme.onSurfaceVariant,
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
      ],
    );
  }

  /// 渲染前置依赖区块：自动比对本地 Mods 目录与安装记录，清晰标明已安装/已禁用/未安装并附中文对照
  Widget _buildRequirementsSection(
    BuildContext context,
    ThemeData theme,
    NexusMod mod,
  ) {
    final installedDownloadIds = widget.settingsService.downloads
        .where((d) => d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();
    final downloadedPendingIds = widget.settingsService.downloads
        .where((d) => !d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();

    final matchResults = mod.requirements
        .map(
          (req) => InstalledModMatcher.matchRequirement(
            req: req,
            localScan: _localScan,
            installedDownloadModIds: installedDownloadIds,
            downloadedPendingModIds: downloadedPendingIds,
          ),
        )
        .toList();

    final installedCount =
        matchResults.where((r) => r.state.isInstalled).length;
    final totalCount = mod.requirements.length;
    final allReady = totalCount > 0 && installedCount == totalCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.account_tree_outlined,
              color: theme.colorScheme.secondary,
              size: 17,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                totalCount > 0
                    ? '必装前置 MOD（已装 $installedCount/$totalCount）'
                    : '必装前置 MOD',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (allReady)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF1B8A5A).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  '前置已齐全',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1B8A5A),
                  ),
                ),
              ),
            if (totalCount > 0)
              IconButton(
                tooltip: '重新检测本地已装前置',
                visualDensity: VisualDensity.compact,
                icon: _refreshingLocalScan
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 17),
                onPressed: _refreshingLocalScan
                    ? null
                    : () => _refreshLocalInstalledScan(showFeedback: true),
              ),
          ],
        ),
        if (totalCount > 0 && !_localScan.scannedDirectory)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 2),
            child: Text(
              '提示：当前仅参考下载记录；在「本地模组」连接目录/Shizuku 后可自动精确核对全部本地前置。',
              style: TextStyle(
                fontSize: 11,
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        const SizedBox(height: 6),
        if (mod.requirements.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Text(
              '该 MOD 无需额外前置依赖，或仅需基础 SMAPI 框架。',
              style: TextStyle(fontSize: 12.5),
            ),
          )
        else
          ...List.generate(mod.requirements.length, (i) {
            final req = mod.requirements[i];
            final match = matchResults[i];
            final canJumpInternal =
                !req.externalRequirement && req.modId != null;
            final zhName = widget.settingsService.settings.autoTranslate
                ? _zhReqNames[req.modName]
                : null;
            final hasZh = zhName != null && zhName != req.modName;

            final Color badgeColor;
            final IconData leadingIcon;
            switch (match.state) {
              case RequirementInstallState.installed:
              case RequirementInstallState.smapiReady:
                badgeColor = const Color(0xFF1B8A5A);
                leadingIcon = Icons.check_circle_rounded;
                break;
              case RequirementInstallState.installedDisabled:
                badgeColor = const Color(0xFFD97706);
                leadingIcon = Icons.pause_circle_filled_rounded;
                break;
              case RequirementInstallState.downloadedPendingInstall:
                badgeColor = Colors.blue.shade700;
                leadingIcon = Icons.download_done_rounded;
                break;
              case RequirementInstallState.notInstalled:
                badgeColor = theme.colorScheme.outline;
                leadingIcon = canJumpInternal
                    ? Icons.extension_rounded
                    : Icons.public_rounded;
                break;
            }

            final isPendingInstall = match.state ==
                RequirementInstallState.downloadedPendingInstall;

            final subtitleParts = <String>[];
            if (hasZh) subtitleParts.add(req.modName);
            if (match.installedVersion != null) {
              subtitleParts.add('本地 v${match.installedVersion}');
            } else if (match.sourceHint != null &&
                (match.state.isInstalled || isPendingInstall)) {
              subtitleParts.add(match.sourceHint!);
            }
            if (req.notes.isNotEmpty) {
              subtitleParts.add('要求: ${req.notes}');
            }

            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(
                color: (match.state.isInstalled || isPendingInstall)
                    ? badgeColor.withValues(alpha: 0.06)
                    : theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: (match.state.isInstalled || isPendingInstall)
                      ? badgeColor.withValues(alpha: 0.28)
                      : theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    leadingIcon,
                    size: 19,
                    color: (match.state.isInstalled || isPendingInstall)
                        ? badgeColor
                        : theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              hasZh ? zhName : req.modName,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: badgeColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                match.state.label,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: badgeColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (subtitleParts.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitleParts.join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (isPendingInstall)
                    FilledButton(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: _openDownloadManager,
                      child: const Text(
                        '去装入',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    )
                  else if (match.state.isInstalled)
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: () async {
                        if (canJumpInternal) {
                          await Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ModDetailPage(
                                modId: req.modId!,
                                settingsService: widget.settingsService,
                                apiService: widget.apiService,
                                compatService: widget.compatService,
                                translationService: widget.translationService,
                                installerService: widget.installerService,
                                downloadManager: widget.downloadManager,
                              ),
                            ),
                          );
                          _refreshLocalInstalledScan();
                        } else if (req.url.isNotEmpty) {
                          launchUrl(
                            Uri.parse(req.url),
                            mode: LaunchMode.externalApplication,
                          );
                        }
                      },
                      child: Text(
                        canJumpInternal ? '查看' : '外链',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    )
                  else
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: () async {
                        if (canJumpInternal) {
                          await Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ModDetailPage(
                                modId: req.modId!,
                                settingsService: widget.settingsService,
                                apiService: widget.apiService,
                                compatService: widget.compatService,
                                translationService: widget.translationService,
                                installerService: widget.installerService,
                                downloadManager: widget.downloadManager,
                              ),
                            ),
                          );
                          _refreshLocalInstalledScan();
                        } else if (req.url.isNotEmpty) {
                          launchUrl(
                            Uri.parse(req.url),
                            mode: LaunchMode.externalApplication,
                          );
                        }
                      },
                      child: Text(
                        canJumpInternal ? '去安装' : '外链',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                ],
              ),
            );
          }),
      ],
    );
  }

  /// 渲染单个结构化 BBCode 区块（标题 / 真正可展开折叠面板 / 等宽代码块 / 要点列表 / 正文）
  Widget _buildStructuredBlock(BuildContext context, BbcodeBlock block) {
    final theme = Theme.of(context);
    switch (block.type) {
      case BbcodeBlockType.heading:
        return Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 6),
          child: Container(
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: theme.colorScheme.primary, width: 3),
              ),
            ),
            child: Text(
              block.content,
              style: theme.textTheme.titleSmall?.copyWith(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        );

      case BbcodeBlockType.spoiler:
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              dense: true,
              tilePadding: const EdgeInsets.symmetric(horizontal: 10),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              leading: Icon(
                Icons.unfold_more_rounded,
                size: 16,
                color: theme.colorScheme.primary,
              ),
              title: Text(
                block.title ?? '折叠内容（点击展开）',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    block.content,
                    style: const TextStyle(fontSize: 12.5, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        );

      case BbcodeBlockType.code:
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark
                ? Colors.black.withValues(alpha: 0.35)
                : const Color(0xFFF1EFEA),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: SelectableText(
            block.content,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        );

      case BbcodeBlockType.bulletList:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: block.items
                .map(
                  (item) => Padding(
                    padding: const EdgeInsets.only(bottom: 4, left: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• ',
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Expanded(
                          child: SelectableText(
                            item,
                            style: const TextStyle(fontSize: 12.5, height: 1.48),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
        );

      case BbcodeBlockType.paragraph:
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: SelectableText(
            block.content,
            style: const TextStyle(fontSize: 12.8, height: 1.55),
          ),
        );
    }
  }

  Widget _metaPill(String text) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 11)),
    );
  }

  /// 处理 MOD 名称右侧点赞按钮点击：登录后直接同步至原 N 网作者 MOD 的点赞
  Future<void> _handleToggleEndorse(NexusMod mod) async {
    if (_endorsing) return;
    final user = widget.settingsService.userProfile;
    final hasApiKey =
        widget.settingsService.settings.nexusApiKey.trim().isNotEmpty;
    if (!user.isSignedIn && !hasApiKey) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请先在「我的」登录 N 网账号，登录后点赞将直接同步给原 N 网作者！'),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }

    final currentlyEndorsed = widget.settingsService.isEndorsed(mod.modId);
    final targetEndorse = !currentlyEndorsed;
    setState(() => _endorsing = true);

    try {
      // 如果是从列表刚点进来还未拿到 GraphQL uid，先尝试轻量补一次详情确保 uid 完整
      var activeMod = mod;
      if (!hasApiKey && activeMod.uid.isEmpty) {
        try {
          final fetched = await widget.apiService.fetchModDetail(mod.modId);
          if (fetched != null) {
            activeMod = fetched;
            if (mounted) {
              setState(() => _mod = fetched);
            }
          }
        } catch (_) {}
      }

      late final ModEndorseResult res;
      if (hasApiKey) {
        res = await widget.apiService.endorseModWithApiKey(
          modId: activeMod.modId,
          version: activeMod.version,
          endorse: targetEndorse,
        );
      } else if (NexusWebViewPage.isSupportedPlatform) {
        if (!mounted) return;
        res = await NexusWebViewPage.trySilentEndorseMod(
          context: context,
          modId: activeMod.modId,
          modUid: activeMod.uid,
          endorse: targetEndorse,
        );
      } else if (Platform.isWindows) {
        if (!mounted) return;
        res = await WindowsNexusWebViewPage.trySilentEndorseMod(
          context: context,
          modId: activeMod.modId,
          modUid: activeMod.uid,
          endorse: targetEndorse,
        );
      } else {
        res = ModEndorseResult.fromRawError(
          '当前平台暂不支持免密钥网页点赞，请在「我的」配置 N 网 API Key 后重试。',
          targetEndorse: targetEndorse,
        );
      }

      if (!mounted) return;
      if (res.success) {
        await widget.settingsService.setEndorsed(activeMod.modId, res.endorsed);
        if (mounted) {
          setState(() {
            if (res.endorsed != currentlyEndorsed) {
              _endorseCountDelta += res.endorsed ? 1 : -1;
            }
          });
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.message),
            duration: const Duration(seconds: 3),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.message),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _endorsing = false);
      }
    }
  }

  /// MOD 名称右侧紧凑点赞按钮（同步至原 N 网作者 MOD）
  Widget _buildEndorseButton(ThemeData theme, NexusMod mod) {
    final isSignedIn = widget.settingsService.userProfile.isSignedIn ||
        widget.settingsService.settings.nexusApiKey.trim().isNotEmpty;
    final isEndorsed = widget.settingsService.isEndorsed(mod.modId);

    final tooltip = !isSignedIn
        ? '登录后点击可直接点赞并同步至 N 网原作者'
        : (isEndorsed ? '已同步点赞至 N 网，点击可取消赞' : '点赞并同步至 N 网原作者');

    final bgColor = isEndorsed
        ? theme.colorScheme.primary
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55);
    final fgColor = isEndorsed
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.primary;
    final borderColor = isEndorsed
        ? theme.colorScheme.primary
        : theme.colorScheme.primary.withValues(alpha: 0.35);

    return Tooltip(
      message: tooltip,
      child: Material(
        color: bgColor,
        shape: StadiumBorder(side: BorderSide(color: borderColor, width: 1)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _endorsing ? null : () => _handleToggleEndorse(mod),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_endorsing)
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: fgColor,
                    ),
                  )
                else
                  Icon(
                    isEndorsed
                        ? Icons.thumb_up_rounded
                        : Icons.thumb_up_outlined,
                    size: 13.5,
                    color: fgColor,
                  ),
                const SizedBox(width: 4),
                Text(
                  _endorsing ? '同步中' : (isEndorsed ? '已赞' : '点赞'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: fgColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(
    BuildContext context,
    NexusMod mod,
    SmapiCompatibility compat,
    bool isDesktopWide,
  ) {
    final theme = Theme.of(context);
    final hasZhTitle = _zhTitle != null && _zhTitle != mod.name;

    void openFullImage() {
      if (mod.pictureUrl.isEmpty) return;
      showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              InteractiveViewer(
                child: CachedNetworkImage(
                  imageUrl: mod.pictureUrl,
                  fit: BoxFit.contain,
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton.filledTonal(
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final platformBannerColor = switch (compat.platformSupport) {
      ModPlatformSupport.pcAndAndroid => const Color(0xFF1B8A5A),
      ModPlatformSupport.androidCaution => const Color(0xFFD97706),
      ModPlatformSupport.pcOnly => const Color(0xFFC62828),
    };

    // 检测当前正在浏览的这个 MOD 本身是否已经在本地安装或已下载待装入
    final selfInstalledIds = widget.settingsService.downloads
        .where((d) => d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();
    final selfPendingIds = widget.settingsService.downloads
        .where((d) => !d.installed && d.modId > 0)
        .map((d) => d.modId)
        .toSet();
    final selfMatch = InstalledModMatcher.matchRequirement(
      req: ModRequirement(
        modId: mod.modId,
        modName: mod.name,
        notes: '',
        url: '',
        externalRequirement: false,
      ),
      localScan: _localScan,
      installedDownloadModIds: selfInstalledIds,
      downloadedPendingModIds: selfPendingIds,
    );
    final hasSelfStatus =
        selfMatch.state != RequirementInstallState.notInstalled;
    final hasNewerRemoteVer = selfMatch.state ==
            RequirementInstallState.installed &&
        selfMatch.installedVersion != null &&
        mod.version.isNotEmpty &&
        LocalModHealthService.isRemoteVersionNewer(
          mod.version,
          selfMatch.installedVersion!,
        );

    Widget? buildSelfInstallBanner() {
      if (!hasSelfStatus) return null;
      final Color bg;
      final IconData icon;
      final String label;
      VoidCallback? onTap;

      switch (selfMatch.state) {
        case RequirementInstallState.installed:
          bg = const Color(0xFF1B8A5A);
          icon = Icons.check_circle_rounded;
          final verStr = selfMatch.installedVersion != null
              ? ' v${selfMatch.installedVersion}'
              : '';
          label = hasNewerRemoteVer
              ? '已安装$verStr · N网有新版 v${mod.version}'
              : '已安装$verStr（无需重复下载）';
          break;
        case RequirementInstallState.smapiReady:
          bg = const Color(0xFF1B8A5A);
          icon = Icons.check_circle_rounded;
          label = 'SMAPI 启动器已就绪（无需装进 Mods）';
          break;
        case RequirementInstallState.installedDisabled:
          bg = const Color(0xFFD97706);
          icon = Icons.pause_circle_filled_rounded;
          label = '本地已安装（当前已禁用，去「本地模组」开启即可）';
          break;
        case RequirementInstallState.downloadedPendingInstall:
          bg = Colors.blue.shade700;
          icon = Icons.download_done_rounded;
          label = '已下载压缩包 · 点击前往下载管理装入 ↗';
          onTap = _openDownloadManager;
          break;
        case RequirementInstallState.notInstalled:
          return null;
      }

      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: Colors.white),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final selfBanner = buildSelfInstallBanner();
    final detectedConflicts = _detectCurrentModConflicts(mod, compat);
    final activeConflicts =
        detectedConflicts.where((c) => !c.isCurrentlyDisabled).toList();

    Widget? buildConflictBanner() {
      if (detectedConflicts.isEmpty) return null;
      final hasHigh = activeConflicts
          .any((c) => c.severity == ModConflictSeverity.high);
      final hasActive = activeConflicts.isNotEmpty;
      final Color accent = !hasActive
          ? theme.colorScheme.outline
          : (hasHigh ? const Color(0xFFC62828) : const Color(0xFFD97706));

      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: accent.withValues(alpha: 0.32)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    hasActive
                        ? (hasHigh
                            ? Icons.error_outline_rounded
                            : Icons.warning_amber_rounded)
                        : Icons.info_outline_rounded,
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      hasActive
                          ? '检测到与本地已装 MOD 存在 ${activeConflicts.length} 项冲突'
                          : '检测到 ${detectedConflicts.length} 项潜在冲突（对应模组已禁用，暂不影响）',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ...detectedConflicts.map((hit) {
                final itemAccent = hit.isCurrentlyDisabled
                    ? theme.colorScheme.outline
                    : (hit.severity == ModConflictSeverity.high
                        ? const Color(0xFFC62828)
                        : const Color(0xFFD97706));
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: itemAccent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              hit.isCurrentlyDisabled
                                  ? '已禁用'
                                  : hit.severity.label,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: itemAccent,
                              ),
                            ),
                          ),
                          Text(
                            hit.conflictingModName,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '· ${hit.sourceLabel}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hit.reason,
                        style: TextStyle(
                          fontSize: 11.2,
                          height: 1.35,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
      );
    }

    final conflictBanner = buildConflictBanner();
    final langInfo = ModLocalizationService.analyzeRemoteMod(
      mod,
      files: _files,
    );
    final langColor = switch (langInfo.support) {
      RemoteChineseSupport.builtInChinese => const Color(0xFF1B8A5A),
      RemoteChineseSupport.noTextNeeded => theme.colorScheme.outline,
      RemoteChineseSupport.missingChinese => const Color(0xFFD97706),
    };

    final infoContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasZhTitle ? _zhTitle! : mod.name,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      fontSize: isDesktopWide ? 17 : 15.5,
                    ),
                  ),
                  if (hasZhTitle) ...[
                    const SizedBox(height: 2),
                    Text(
                      mod.name,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            _buildEndorseButton(theme, mod),
          ],
        ),
        ?selfBanner,
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CompatBadge(compat: compat, compact: true),
            PlatformSupportBadge(compat: compat, compact: false),
            // 醒目语言/汉化状态徽章（无内置中文时点击直接切到「汉化」页一键搜汉化包）
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                setState(() => _selectedDetailTab = 3);
                if (!_zhTransLoaded && !_zhTransLoading) {
                  _loadChineseTranslations();
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: langColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: langColor.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.translate_rounded, size: 11.5, color: langColor),
                    const SizedBox(width: 3),
                    Text(
                      langInfo.support == RemoteChineseSupport.missingChinese
                          ? '无内置中文 · 找汉化'
                          : langInfo.support.label,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: langColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _metaPill(
              ModCategoryGroup.translateRawCategory(mod.categoryName),
            ),
            _metaPill('作者: ${mod.author}'),
            if (mod.version.isNotEmpty) _metaPill('v${mod.version}'),
            _metaPill(
              '👍 ${StardewTheme.formatCount((mod.endorsements + _endorseCountDelta).clamp(0, 1 << 30))} · ⬇️ ${StardewTheme.formatCount(mod.downloads)}',
            ),
            if (mod.updatedAt != null)
              Text(
                '更新 ${DateFormat('yyyy-MM-dd').format(mod.updatedAt!.toLocal())}',
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.outline,
                ),
              ),
          ],
        ),
        if (langInfo.supportedLanguagesZh.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.language_rounded,
                size: 13.5,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  '支持语言：${langInfo.supportedLanguagesZh.take(8).join('、')}${langInfo.supportedLanguagesZh.length > 8 ? ' 等 ${langInfo.supportedLanguagesZh.length} 种' : ''}',
                  style: TextStyle(
                    fontSize: 11,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
        if (compat.platformReason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: platformBannerColor.withValues(alpha: 0.09),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: platformBannerColor.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  compat.platformSupport == ModPlatformSupport.pcOnly
                      ? Icons.desktop_windows_rounded
                      : (compat.platformSupport ==
                              ModPlatformSupport.androidCaution
                          ? Icons.info_outline_rounded
                          : Icons.check_circle_outline_rounded),
                  size: 14,
                  color: platformBannerColor,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    compat.platformReason,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: platformBannerColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        ?conflictBanner,
      ],
    );

    if (isDesktopWide) {
      return Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (mod.pictureUrl.isNotEmpty) ...[
                GestureDetector(
                  onTap: openFullImage,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 268,
                        height: 158,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            CachedNetworkImage(
                              imageUrl: mod.pictureUrl,
                              fit: BoxFit.cover,
                            ),
                            Positioned(
                              right: 6,
                              bottom: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.zoom_in_rounded,
                                        size: 12, color: Colors.white),
                                    SizedBox(width: 2),
                                    Text(
                                      '大图',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
              ],
              Expanded(child: infoContent),
            ],
          ),
        ),
      );
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mod.pictureUrl.isNotEmpty)
            GestureDetector(
              onTap: openFullImage,
              child: AspectRatio(
                aspectRatio: 16 / 8,
                child: CachedNetworkImage(
                  imageUrl: mod.pictureUrl,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: infoContent,
          ),
        ],
      ),
    );
  }

  Widget _buildDetailTabBox(int index, IconData icon, String label) {
    final selected = _selectedDetailTab == index;
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        setState(() => _selectedDetailTab = index);
        if (index == 3 && !_zhTransLoaded && !_zhTransLoading) {
          _loadChineseTranslations();
        }
        if (index == 4 && !_similarLoaded && !_similarLoading) {
          _loadSimilarMods();
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary
              : theme.cardColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? theme.colorScheme.primary
                : theme.colorScheme.outlineVariant,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: selected
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurface,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileRow(ModFile file, {bool isRecommended = false}) {
    final theme = Theme.of(context);
    final activeTask = _mod != null
        ? widget.downloadManager.findActiveTask(_mod!.modId, file.fileId)
        : null;
    final isDownloading = activeTask != null;
    final isPreparing = _preparingFileIds.contains(file.fileId);
    final progress = activeTask?.progress ?? 0.0;
    final dateStr = file.uploadedTimestamp > 0
        ? DateFormat('yyyy-MM-dd').format(
            DateTime.fromMillisecondsSinceEpoch(file.uploadedTimestamp * 1000),
          )
        : '';

    final zhName = _showOriginalFiles ? null : _zhFileNames[file.fileId];
    final zhDesc = _showOriginalFiles ? null : _zhFileDescs[file.fileId];
    final rawDesc = BbcodeParser.toReadableText(file.description);
    final shownDesc =
        (zhDesc != null && zhDesc.isNotEmpty) ? zhDesc : rawDesc;
    final isExpanded = _expandedFileDescIds.contains(file.fileId);
    final isLongDesc =
        shownDesc.length > 90 || shownDesc.split('\n').length > 3;

    final upperCat = file.category.toUpperCase();
    final Color badgeBg;
    final Color badgeFg;
    final String badgeText;
    if (isRecommended) {
      badgeBg = const Color(0xFF1B8A5A);
      badgeFg = Colors.white;
      badgeText = '主文件 · 推荐';
    } else if (upperCat == 'MAIN') {
      badgeBg = theme.colorScheme.primaryContainer;
      badgeFg = theme.colorScheme.onPrimaryContainer;
      badgeText = '主文件';
    } else if (upperCat == 'UPDATE') {
      badgeBg = Colors.blue.withValues(alpha: 0.14);
      badgeFg = Colors.blue.shade800;
      badgeText = '更新补丁';
    } else if (upperCat == 'OPTIONAL') {
      badgeBg = const Color(0xFFD97706).withValues(alpha: 0.14);
      badgeFg = const Color(0xFFB45309);
      badgeText = '可选文件';
    } else {
      badgeBg = theme.colorScheme.surfaceContainerHighest;
      badgeFg = theme.colorScheme.onSurfaceVariant;
      badgeText = file.categoryLabel;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isRecommended
            ? const Color(0xFF1B8A5A).withValues(alpha: 0.04)
            : null,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isRecommended
              ? const Color(0xFF1B8A5A).withValues(alpha: 0.45)
              : theme.colorScheme.outlineVariant,
          width: isRecommended ? 1.2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: badgeFg,
                            ),
                          ),
                        ),
                        Text(
                          zhName != null && zhName.isNotEmpty
                              ? zhName
                              : file.name,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    if (zhName != null && zhName != file.name) ...[
                      const SizedBox(height: 2),
                      Text(
                        file.name,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 30,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: isPreparing
                      ? null
                      : (isDownloading
                          ? _openDownloadManager
                          : () => _handleDownload(file)),
                  icon: isPreparing
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          isDownloading
                              ? Icons.downloading_rounded
                              : Icons.download_rounded,
                          size: 14,
                        ),
                  label: Text(
                    isPreparing
                        ? '连接中'
                        : (isDownloading
                            ? '${(progress * 100).toInt()}%'
                            : '下载'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '版本：${file.version.isEmpty ? '-' : file.version} · ${file.formattedSize}${dateStr.isNotEmpty ? ' · $dateStr' : ''}',
            style: TextStyle(
              fontSize: 11,
              color: theme.colorScheme.outline,
            ),
          ),
          if (shownDesc.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              shownDesc,
              maxLines: isExpanded ? null : 4,
              overflow: isExpanded ? null : TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, height: 1.45),
            ),
            if (isLongDesc)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () {
                    setState(() {
                      if (isExpanded) {
                        _expandedFileDescIds.remove(file.fileId);
                      } else {
                        _expandedFileDescIds.add(file.fileId);
                      }
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      isExpanded ? '收起说明 ▴' : '展开完整说明 ▾',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
          if (isDownloading) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: progress, minHeight: 3),
          ],
        ],
      ),
    );
  }
}
