import '../models/mod_models.dart';
import 'installed_mod_matcher.dart';

/// MOD 冲突严重程度
enum ModConflictSeverity {
  /// 高危/功能不兼容（作者明确声明不兼容、底层框架互斥、同名原版与续作重复加载）
  high('严重冲突'),

  /// 资源覆盖冲突（同为全图调色、建筑外观、UI 皮肤、全员肖像或同槽位农场地图）
  medium('覆盖冲突');

  const ModConflictSeverity(this.label);
  final String label;
}

/// 单条 MOD 冲突检测命中结果
class ModConflictHit {
  const ModConflictHit({
    required this.conflictingModName,
    required this.severity,
    required this.reason,
    required this.sourceLabel,
    this.conflictingNexusId = 0,
    this.conflictingVersion,
    this.isCurrentlyDisabled = false,
    this.rawEvidence,
  });

  /// 本地已安装的冲突 MOD 名称
  final String conflictingModName;

  /// 冲突严重级别
  final ModConflictSeverity severity;

  /// 面向中文玩家的清晰冲突原因说明
  final String reason;

  /// 命中来源标签（如「作者原文声明」「经典互斥规则」「同名分支重复」）
  final String sourceLabel;

  /// 冲突 MOD 的 Nexus ID（若有）
  final int conflictingNexusId;

  /// 冲突 MOD 的本地版本（若有）
  final String? conflictingVersion;

  /// 该冲突 MOD 在本地当前是否已被禁用（禁用状态不会实际触发冲突，仅作提醒）
  final bool isCurrentlyDisabled;

  /// 从作者说明或 SMAPI 警告中摘录的原始英文依据（可选展示）
  final String? rawEvidence;
}

/// 星露谷 MOD 冲突智能检测引擎
/// 综合四大维度比对「即将查看/下载的 MOD」与「本地已安装 MOD 列表」：
/// 1. 解析目标 MOD 作者正文/简介中的不兼容声明（支持 Nexus 链接 ID 精确匹配与英文名匹配，自动排除否定误报）；
/// 2. 星露谷社区经典互斥家族规则库（全图调色、全建筑外观、全 UI 皮肤、全镇肖像、多配偶底层、背包扩容、SVE 农场槽位等）；
/// 3. SMAPI 官方兼容库 warnings / summary 冲突与替代告警；
/// 4. 同名原版与续作/重制分支检测（如 XXX vs XXX Continued / Redux / Unofficial，防同装重复报错）。
class ModConflictService {
  /// 通用底层框架或极短高频词：避免作者文中泛泛提及时误判为冲突
  static const Set<String> _genericFrameworkNames = {
    'smapi',
    'smapistardewmoddingapi',
    'contentpatcher',
    'spacecore',
    'jsonassets',
    'farmtypemanager',
    'genericmodconfigmenu',
    'gmcm',
    'mailframeworkmod',
    'expandedpreconditionsutility',
    'alternativetextures',
    'fashionsense',
    'stardewvalley',
    'stardew',
    'valley',
    'patcher',
    'framework',
    'custom',
    'better',
  };

  /// 通用底层框架 Nexus ID（除非作者明文点名且带具体链接，避免误伤）
  static const Set<int> _genericFrameworkIds = {
    2400, // SMAPI
    1915, // Content Patcher
    1348, // SpaceCore
    5098, // GMCM
    3231, // Farm Type Manager
  };

  /// 星露谷社区公认高发互斥家族规则库
  static const List<_ExclusiveGroupRule> _exclusiveGroups = [
    _ExclusiveGroupRule(
      id: 'world_recolor',
      title: '全图色调美化（Recolor）',
      severity: ModConflictSeverity.medium,
      reason: '两者均全局替换户外地表、草地与植被色调，同时启用会导致地图色块割裂或后加载者完全覆盖前者。',
      nexusIds: {
        5255, // DaisyNiko's Earthy Recolour
        6367, // Vibrant Pastoral Recolor
        20698, // Vibrant Pastoral Redrawn
        1869, // Starblue Valley
        2995, // A Wittily Named Recolor
        4705, // Foliage Redone
        23095, // Soft Slow Seasons
        2771, // Eemie's Just A New Map Recolour
      },
      namePatterns: [
        'earthy recolour',
        'earthy recolor',
        'vibrant pastoral',
        'starblue valley',
        'wittily named recolor',
        'foliage redone',
        'soft slow seasons',
        'universal recolor',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'buildings_overhaul',
      title: '农场与城镇建筑外观全局替换',
      severity: ModConflictSeverity.medium,
      reason: '两者均全量替换农场/城镇建筑外观贴图，同时启用会产生建筑风格混杂或互相覆盖。',
      nexusIds: {
        4542, // Medieval Buildings
        2110, // Hudson Valley Buildings
        1993, // Elle's Seasonal Buildings
        7332, // Way Back Pelican Town
        1451, // Hudson Valley / Victorian
        13031, // Italian Countryside Buildings
        8913, // Gwen's Medieval Craftables / Medieval SVE
        10607, // Elle's Town Buildings
      },
      namePatterns: [
        'medieval buildings',
        'hudson valley buildings',
        'seasonal buildings',
        'way back pelican town',
        'italian countryside buildings',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'interiors_overhaul',
      title: '室内全局配色美化',
      severity: ModConflictSeverity.medium,
      reason: '两者均全局替换室内地板与墙壁贴图，同时启用会互相覆盖导致室内配色错乱。',
      nexusIds: {
        14790, // DaisyNiko's Earthy Interiors
        6098, // Rustic Country Town Interiors
        19773, // Warm Cozy Interiors / similar
      },
      namePatterns: [
        'earthy interiors',
        'rustic country town interiors',
        'vibrant pastoral interiors',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'ui_interface_skin',
      title: '全局 UI 界面皮肤',
      severity: ModConflictSeverity.medium,
      reason: '两者均全局覆盖游戏菜单、对话框与工具栏皮肤，同时启用会导致界面元素错位或后者完全覆盖前者。',
      nexusIds: {
        6166, // Overgrown Flowery Interface
        13658, // Earthy Interface
        4697, // Vintage Interface
        6654, // Vintage Interface Multipack
        14284, // Starry Ocean Interface
      },
      namePatterns: [
        'overgrown flowery interface',
        'earthy interface',
        'vintage interface',
        'starry ocean interface',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'npc_portrait_overhaul',
      title: '全镇 NPC 肖像大包',
      severity: ModConflictSeverity.medium,
      reason: '两者均全量替换原版 NPC 对话肖像，同时启用会导致画风混杂或后加载的肖像包覆盖前者。',
      nexusIds: {
        5450, // Seasonal Cute Characters
        4745, // DCBurger's High Res Portrait Mod
        11491, // Nyapu's Portraits
        5269, // Talkohlooey's Portraits
        2181, // Leyalluna's Portraits
      },
      namePatterns: [
        'seasonal cute characters',
        'dcburger',
        "nyapu's portraits",
        'nyapu portraits',
        "talkohlooey's portraits",
        "leyalluna's portraits",
      ],
    ),
    _ExclusiveGroupRule(
      id: 'multi_spouse_core',
      title: '多配偶/婚姻核心底层框架',
      severity: ModConflictSeverity.high,
      reason: '两者均为修改婚礼、床位与多配偶存档逻辑的底层核心框架，同时安装会导致严重的婚礼卡死或存档异常！',
      nexusIds: {
        10021, // Free Love
        20599, // PolyamorySweet
        6227, // Multiple Spouses
      },
      namePatterns: [
        'free love',
        'polyamorysweet',
        'polyamory sweet',
        'multiple spouses',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'backpack_upgrade_core',
      title: '背包扩容底层框架',
      severity: ModConflictSeverity.high,
      reason: '两者均重写皮埃尔商店背包购买逻辑与背包格子上限，同时安装极易引发背包栏位错乱或商店报错。',
      nexusIds: {
        1845, // Bigger Backpack
        21591, // The Return Of More Backpack Upgrades
      },
      namePatterns: [
        'bigger backpack',
        'more backpack upgrades',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'ring_slots_core',
      title: '戒指装备槽位扩容框架',
      severity: ModConflictSeverity.high,
      reason: '两者均修改人物装备栏的戒指槽位数量，同时启用会产生槽位重叠或戒指丢失风险。',
      nexusIds: {
        3214, // Wear More Rings
        2054, // More Rings
      },
      namePatterns: [
        'wear more rings',
        'more rings',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'sve_standard_farm_map',
      title: 'SVE 标准农场替换地图槽位',
      severity: ModConflictSeverity.high,
      reason: '两者均替换原版「标准农场」地图槽位，不能同时启用（需在本地模组中仅保留其中一张农场地图）。',
      nexusIds: {
        // SVE 附属农场常见打包为独立文件夹名，主要靠精准名称识别
      },
      namePatterns: [
        "grandpa's farm",
        'grandpas farm',
        'immersive farm 2 remastered',
        'frontier farm',
      ],
    ),
    _ExclusiveGroupRule(
      id: 'ui_info_suite_versions',
      title: 'UI Info Suite 新旧版本冲突',
      severity: ModConflictSeverity.high,
      reason: '两者为同一信息提示插件的旧版与重制版，同时安装会导致 UI 重复渲染与 SMAPI 红字报错。',
      nexusIds: {
        1150, // UI Info Suite (1.5 legacy)
        20944, // UI Info Suite 2 (Unofficial / Nexus mirror)
      },
      namePatterns: [
        'ui info suite',
        'uiinfosuite',
      ],
    ),
  ];

  /// 精准检测目标 MOD 与用户本地已装 MOD 之间的全部潜在冲突
  static List<ModConflictHit> detectConflicts({
    required NexusMod targetMod,
    required LocalInstalledScanResult localScan,
    List<DownloadedModRecord> installedDownloads = const [],
    SmapiCompatibility? compat,
  }) {
    // 1. 汇总本地已安装 MOD 列表（优先使用本地目录实扫数据，再用下载记录补齐缺失项）
    final candidates = _buildInstalledCandidates(
      localScan: localScan,
      installedDownloads: installedDownloads,
    );
    if (candidates.isEmpty) return const [];

    // 剔除当前 MOD 自身及其必装前置（避免自身或必装前置被误报为冲突）
    final targetNorm = _normalize(targetMod.name);
    final reqIds = targetMod.requirements
        .map((r) => r.modId)
        .whereType<int>()
        .where((id) => id > 0)
        .toSet();
    final reqNorms = targetMod.requirements
        .map((r) => _normalize(r.modName))
        .where((s) => s.length >= 4)
        .toSet();

    final others = candidates.where((c) {
      if (c.nexusId > 0 && c.nexusId == targetMod.modId) return false;
      if (c.nexusId > 0 && reqIds.contains(c.nexusId)) return false;
      final cNorm = _normalize(c.name);
      if (cNorm.isNotEmpty && cNorm == targetNorm) return false;
      if (cNorm.isNotEmpty && reqNorms.contains(cNorm)) return false;
      return true;
    }).toList();
    if (others.isEmpty) return const [];

    final hitsByKey = <String, ModConflictHit>{};

    void addHit(String dedupKey, ModConflictHit hit) {
      final existing = hitsByKey[dedupKey];
      if (existing == null) {
        hitsByKey[dedupKey] = hit;
        return;
      }
      // 优先保留严重程度更高（或当前已启用）的冲突提示
      if (hit.severity == ModConflictSeverity.high &&
          existing.severity != ModConflictSeverity.high) {
        hitsByKey[dedupKey] = hit;
      }
    }

    // ==================== 维度 1：解析作者原文（description + summary）冲突声明 ====================
    final parsedText = _extractExplicitConflictSignals(
      '${targetMod.summary}\n${targetMod.description}',
    );
    for (final local in others) {
      final key = _candidateKey(local);

      // 1A. 作者在冲突段落里直接放了该 MOD 的 Nexus ID 链接（最高置信度）
      if (local.nexusId > 0 &&
          parsedText.mentionedNexusIds.containsKey(local.nexusId)) {
        final snippet = parsedText.mentionedNexusIds[local.nexusId]!;
        addHit(
          key,
          ModConflictHit(
            conflictingModName: local.name,
            conflictingNexusId: local.nexusId,
            conflictingVersion:
                local.version.isNotEmpty && local.version != '-'
                    ? local.version
                    : null,
            isCurrentlyDisabled: !local.enabled,
            severity: ModConflictSeverity.high,
            sourceLabel: '作者原文声明',
            reason: '作者在说明中明确点名与本地已装的「${local.name}」存在不兼容或冲突关系。',
            rawEvidence: snippet,
          ),
        );
        continue;
      }

      // 1B. 作者在冲突句/冲突小节里点名了本地已装 MOD 的英文原名
      final matchEvidence = _matchLocalNameInConflictLines(
        local: local,
        conflictLines: parsedText.conflictLines,
      );
      if (matchEvidence != null) {
        addHit(
          key,
          ModConflictHit(
            conflictingModName: local.name,
            conflictingNexusId: local.nexusId,
            conflictingVersion:
                local.version.isNotEmpty && local.version != '-'
                    ? local.version
                    : null,
            isCurrentlyDisabled: !local.enabled,
            severity: ModConflictSeverity.high,
            sourceLabel: '作者原文声明',
            reason: '作者在兼容说明中提到与「${local.name}」不兼容或不能同时启用。',
            rawEvidence: matchEvidence,
          ),
        );
      }
    }

    // ==================== 维度 2：星露谷经典互斥家族规则库 ====================
    for (final rule in _exclusiveGroups) {
      if (!rule.matches(nexusId: targetMod.modId, modName: targetMod.name)) {
        continue;
      }
      for (final local in others) {
        if (!rule.matches(
          nexusId: local.nexusId,
          modName: local.name,
          folderName: local.folderName,
        )) {
          continue;
        }
        addHit(
          _candidateKey(local),
          ModConflictHit(
            conflictingModName: local.name,
            conflictingNexusId: local.nexusId,
            conflictingVersion:
                local.version.isNotEmpty && local.version != '-'
                    ? local.version
                    : null,
            isCurrentlyDisabled: !local.enabled,
            severity: rule.severity,
            sourceLabel: rule.title,
            reason: rule.reason,
          ),
        );
      }
    }

    // ==================== 维度 3：SMAPI 官方兼容库警告交叉检查 ====================
    if (compat != null &&
        (compat.warnings.isNotEmpty || compat.summary.isNotEmpty)) {
      final smapiLines = <String>[
        ...compat.warnings,
        if (_hasConflictKeyword(compat.summary) &&
            !_isNegatedConflict(compat.summary))
          compat.summary,
      ];
      if (smapiLines.isNotEmpty) {
        for (final local in others) {
          final ev = _matchLocalNameInConflictLines(
            local: local,
            conflictLines: smapiLines,
          );
          if (ev != null) {
            addHit(
              _candidateKey(local),
              ModConflictHit(
                conflictingModName: local.name,
                conflictingNexusId: local.nexusId,
                conflictingVersion:
                    local.version.isNotEmpty && local.version != '-'
                        ? local.version
                        : null,
                isCurrentlyDisabled: !local.enabled,
                severity: ModConflictSeverity.high,
                sourceLabel: 'SMAPI 兼容库警告',
                reason: 'SMAPI 官方兼容库标注该模组与「${local.name}」存在已知冲突或替代关系。',
                rawEvidence: ev,
              ),
            );
          }
        }
      }
    }

    // ==================== 维度 4：同名原版 vs 续作/重制分支冲突检测 ====================
    final targetBase = _stripBranchSuffix(targetMod.name);
    if (targetBase.length >= 7 && !_genericFrameworkNames.contains(targetBase)) {
      for (final local in others) {
        final localBase = _stripBranchSuffix(local.name);
        if (localBase.length < 7 || _genericFrameworkNames.contains(localBase)) {
          continue;
        }
        if (localBase == targetBase) {
          addHit(
            _candidateKey(local),
            ModConflictHit(
              conflictingModName: local.name,
              conflictingNexusId: local.nexusId,
              conflictingVersion:
                  local.version.isNotEmpty && local.version != '-'
                      ? local.version
                      : null,
              isCurrentlyDisabled: !local.enabled,
              severity: ModConflictSeverity.high,
              sourceLabel: '同名分支重复',
              reason:
                  '本地已装有同源模组「${local.name}」（可能是旧版、续作或重制分支），同装极易导致功能重复或 SMAPI 启动红字报错。',
            ),
          );
        }
      }
    }

    // 排序：已启用的严重冲突排最前，其次覆盖冲突，已禁用的排最后
    final list = hitsByKey.values.toList()
      ..sort((a, b) {
        if (a.isCurrentlyDisabled != b.isCurrentlyDisabled) {
          return a.isCurrentlyDisabled ? 1 : -1;
        }
        if (a.severity != b.severity) {
          return a.severity == ModConflictSeverity.high ? -1 : 1;
        }
        return a.conflictingModName.compareTo(b.conflictingModName);
      });
    return list;
  }

  /// 快速检查单条下载记录（仅有名称与 Nexus ID 时，在下载管理「一键装入」前复核经典互斥与同名分支）
  static List<ModConflictHit> detectQuickConflictsForRecord({
    required int modId,
    required String modName,
    required LocalInstalledScanResult localScan,
    List<DownloadedModRecord> installedDownloads = const [],
  }) {
    final stub = NexusMod(
      modId: modId,
      name: modName,
      summary: '',
      description: '',
      author: '',
      version: '',
      pictureUrl: '',
      categoryName: '',
      endorsements: 0,
      downloads: 0,
      updatedAt: null,
      createdAt: null,
    );
    return detectConflicts(
      targetMod: stub,
      localScan: localScan,
      installedDownloads: installedDownloads,
    );
  }

  static List<InstalledModSnapshot> _buildInstalledCandidates({
    required LocalInstalledScanResult localScan,
    required List<DownloadedModRecord> installedDownloads,
  }) {
    final list = <InstalledModSnapshot>[...localScan.mods];
    final seenIds = localScan.mods
        .where((m) => m.nexusId > 0)
        .map((m) => m.nexusId)
        .toSet();
    final seenNorms = localScan.mods
        .map((m) => _normalize(m.name))
        .where((s) => s.isNotEmpty)
        .toSet();

    for (final rec in installedDownloads) {
      if (!rec.installed) continue;
      if (rec.modId > 0 && seenIds.contains(rec.modId)) continue;
      final norm = _normalize(rec.modName);
      if (norm.isNotEmpty && seenNorms.contains(norm)) continue;
      if (rec.modId > 0) seenIds.add(rec.modId);
      if (norm.isNotEmpty) seenNorms.add(norm);
      list.add(
        InstalledModSnapshot(
          folderName: rec.modName,
          name: rec.modName,
          version: '',
          nexusId: rec.modId,
          enabled: true,
        ),
      );
    }
    return list;
  }

  static String _candidateKey(InstalledModSnapshot s) {
    if (s.nexusId > 0) return 'id:${s.nexusId}';
    return 'name:${_normalize(s.name)}';
  }

  /// 解析正文中的冲突段落、冲突句及其中直接提及的 Nexus Mod ID
  static ({
    List<String> conflictLines,
    Map<int, String> mentionedNexusIds,
  }) _extractExplicitConflictSignals(String rawText) {
    if (rawText.trim().isEmpty) {
      return (conflictLines: const [], mentionedNexusIds: const {});
    }

    // 先把 BBCode 链接转为保留 URL 与锚文本的易解析形式，再去其他 BBCode 标签
    final normalized = rawText
        .replaceAll('\r\n', '\n')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAllMapped(
          RegExp(r'\[url=([^\]]+)\](.*?)\[/url\]', caseSensitive: false),
          (m) => '${m.group(2) ?? ''} (${m.group(1) ?? ''})',
        )
        .replaceAll(RegExp(r'\[/?[a-zA-Z0-9*]+(?:=[^\]]*)?\]'), ' ');

    final lines = normalized
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList();

    final conflictLines = <String>[];
    final mentionedIds = <int, String>{};
    final nexusUrlReg = RegExp(
      r'nexusmods\.com/stardewvalley/mods/(\d+)',
      caseSensitive: false,
    );

    bool inConflictSection = false;
    int sectionRemainingLines = 0;

    for (final line in lines) {
      final lower = line.toLowerCase();

      // 判断是否进入独立的「不兼容 / 冲突」小节标题（例如 "Incompatibilities:", "Known Conflicts"）
      final isSectionHeading = line.length <= 72 &&
          RegExp(
            r'^(known\s+)?(incompatibilit(y|ies)|conflicts?|incompatible\s+mods?)(\s*:)?$',
            caseSensitive: false,
          ).hasMatch(lower.replaceAll(RegExp(r'[*#\-=_]+'), '').trim());

      if (isSectionHeading) {
        inConflictSection = true;
        sectionRemainingLines = 12;
        continue;
      }

      // 遇到新的常规章节标题时退出冲突小节
      if (inConflictSection &&
          line.length <= 45 &&
          RegExp(
            r'^(requirements?|install(ation)?|changelog|credits?|permissions?|translations?|faq|features?|configuration|config|how\s+to)(\s*:)?$',
            caseSensitive: false,
          ).hasMatch(lower.replaceAll(RegExp(r'[*#\-=_]+'), '').trim())) {
        inConflictSection = false;
        sectionRemainingLines = 0;
        continue;
      }

      final hasDirectConflict =
          _hasConflictKeyword(line) && !_isNegatedConflict(line);

      bool shouldCollect = hasDirectConflict;
      if (!shouldCollect && inConflictSection && sectionRemainingLines > 0) {
        sectionRemainingLines--;
        if (!_isNegatedConflict(line)) {
          shouldCollect = true;
        }
      }

      if (!shouldCollect) continue;

      final trimmedEvidence =
          line.length > 180 ? '${line.substring(0, 180)}...' : line;
      conflictLines.add(trimmedEvidence);

      for (final m in nexusUrlReg.allMatches(line)) {
        final id = int.tryParse(m.group(1) ?? '');
        if (id != null && id > 0 && !_genericFrameworkIds.contains(id)) {
          mentionedIds.putIfAbsent(id, () => trimmedEvidence);
        }
      }
    }

    return (conflictLines: conflictLines, mentionedNexusIds: mentionedIds);
  }

  static bool _hasConflictKeyword(String line) {
    return RegExp(
      r'\b('
      r'incompatible\s+with|'
      r'not\s+compatible\s+with|'
      r'incompatibilit(y|ies)|'
      r'conflicts?\s+with|'
      r'clashes?\s+with|'
      r'does\s+not\s+work\s+with|'
      r"doesn't\s+work\s+with|"
      r'will\s+not\s+work\s+with|'
      r"won't\s+work\s+with|"
      r'do\s+not\s+(use|install)\s+(with|alongside)|'
      r"don't\s+(use|install)\s+(with|alongside)|"
      r'cannot\s+be\s+used\s+with|'
      r"can't\s+be\s+used\s+with|"
      r'mutually\s+exclusive\s+with|'
      r'supersedes|'
      r'breaks\s+compatibility\s+with'
      r')\b',
      caseSensitive: false,
    ).hasMatch(line);
  }

  static bool _isNegatedConflict(String line) {
    return RegExp(
      r'\b('
      r'no\s+known\s+(incompatibilit(y|ies)|conflicts?)|'
      r'no\s+(incompatibilit(y|ies)|conflicts?)|'
      r'none\s+known|'
      r'fully\s+compatible\s+with|'
      r'now\s+compatible\s+with|'
      r'is\s+compatible\s+with|'
      r'fixed\s+(an?\s+)?(incompatibilit(y|ies)|conflicts?)|'
      r'resolved\s+(the\s+)?(incompatibilit(y|ies)|conflicts?)|'
      r'should\s+not\s+conflict|'
      r"doesn't\s+conflict|"
      r'does\s+not\s+conflict'
      r')\b',
      caseSensitive: false,
    ).hasMatch(line);
  }

  static String? _matchLocalNameInConflictLines({
    required InstalledModSnapshot local,
    required List<String> conflictLines,
  }) {
    if (conflictLines.isEmpty) return null;
    if (_genericFrameworkIds.contains(local.nexusId)) return null;

    // 整理该本地模组可匹配的清晰英文名称（去括号说明、过滤过短或通用词）
    final searchTerms = <String>{};
    void addTerm(String raw) {
      final cleaned = raw
          .replaceAll(RegExp(r'\([^)]*\)'), ' ')
          .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
          .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .toLowerCase();
      final norm = cleaned.replaceAll(' ', '');
      if (norm.length >= 6 &&
          !_genericFrameworkNames.contains(norm) &&
          !RegExp(r'^\d+$').hasMatch(norm)) {
        searchTerms.add(cleaned);
      }
    }

    addTerm(local.name);
    if (local.folderName.isNotEmpty) {
      addTerm(local.folderName.replaceFirst(RegExp(r'^\.'), ''));
    }

    if (searchTerms.isEmpty) return null;

    for (final line in conflictLines) {
      final lowerLine = line
          .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .toLowerCase();
      for (final term in searchTerms) {
        // 要求完整词边界匹配，防止把单词前缀误判为冲突
        final pattern = RegExp('(?:^|\\s)${RegExp.escape(term)}(?:\\s|\$)');
        if (pattern.hasMatch(lowerLine)) {
          return line;
        }
      }
    }
    return null;
  }

  /// 去除常见的重制/续作/版本后缀，用于识别同源分支重复安装（如 Combine Machines vs Combine Machines Continued）
  static String _stripBranchSuffix(String rawName) {
    var s = rawName
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .toLowerCase();
    s = s.replaceAll(
      RegExp(
        r'\b(continued|redux|remake|remastered|reborn|revived|updated|'
        r'unofficial|fork|port|lite|plus|legacy|original|classic|'
        r'cp|at|fs|ja|v?\d+(\.\d+)*|1\.6|1\.5)\b',
      ),
      ' ',
    );
    return s.replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
  }

  static String _normalize(String raw) {
    final noParens = raw.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    return noParens
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
  }
}

class _ExclusiveGroupRule {
  const _ExclusiveGroupRule({
    required this.id,
    required this.title,
    required this.severity,
    required this.reason,
    this.nexusIds = const {},
    this.namePatterns = const [],
  });

  final String id;
  final String title;
  final ModConflictSeverity severity;
  final String reason;
  final Set<int> nexusIds;
  final List<String> namePatterns;

  bool matches({
    required int nexusId,
    required String modName,
    String folderName = '',
  }) {
    if (nexusId > 0 && nexusIds.contains(nexusId)) {
      return true;
    }
    final combined =
        '${modName.toLowerCase()} ${folderName.toLowerCase()}'.replaceAll(
      RegExp(r'[_-]+'),
      ' ',
    );
    for (final p in namePatterns) {
      if (combined.contains(p)) {
        return true;
      }
    }
    return false;
  }
}
