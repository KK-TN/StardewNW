import 'dart:math' as math;

/// 供本地模组更新检测与前置依赖体检使用的轻量快照
class LocalModHealthInput {
  const LocalModHealthInput({
    required this.folderName,
    required this.name,
    required this.version,
    required this.uniqueId,
    required this.effectiveNexusId,
    required this.enabled,
    this.allUniqueIds = const [],
    this.requiredDependencyUniqueIds = const [],
  });

  final String folderName;
  final String name;
  final String version;
  final String uniqueId;
  final int effectiveNexusId;
  final bool enabled;
  final List<String> allUniqueIds;
  final List<String> requiredDependencyUniqueIds;
}

/// 单个本地模组检测到的远端新版本信息
class LocalModUpdateInfo {
  const LocalModUpdateInfo({
    required this.folderName,
    required this.nexusId,
    required this.localVersion,
    required this.remoteVersion,
    required this.remoteName,
    this.remoteUpdatedAt,
  });

  final String folderName;
  final int nexusId;
  final String localVersion;
  final String remoteVersion;
  final String remoteName;
  final DateTime? remoteUpdatedAt;
}

/// 缺失/被禁用的单条前置依赖状态
enum MissingDepKind {
  /// 本地根本没有安装该前置
  notInstalled('未安装'),

  /// 本地已安装该前置，但目前被用户禁用了（支持一键重新启用）
  disabledLocally('已禁用');

  const MissingDepKind(this.label);
  final String label;
}

/// 单条缺失前置依赖详情
class MissingDependencyIssue {
  const MissingDependencyIssue({
    required this.requiredUniqueId,
    required this.friendlyName,
    required this.kind,
    this.knownNexusId,
    this.disabledFolderName,
    this.disabledModName,
  });

  final String requiredUniqueId;
  final String friendlyName;
  final MissingDepKind kind;

  /// 若已知该前置的官方 Nexus ID，可直接跳转原 MOD 下载
  final int? knownNexusId;

  /// 若本地已装但被禁用，记录对应文件夹名供一键重新启用
  final String? disabledFolderName;
  final String? disabledModName;
}

/// 某个已启用本地模组的前置体检结果
class ModDependencyAuditEntry {
  const ModDependencyAuditEntry({
    required this.folderName,
    required this.modName,
    required this.issues,
  });

  final String folderName;
  final String modName;
  final List<MissingDependencyIssue> issues;

  bool get hasIssues => issues.isNotEmpty;
}

/// 已知热门星露谷核心前置 UniqueID 信息
class KnownDependencyInfo {
  const KnownDependencyInfo(this.displayName, this.nexusId);
  final String displayName;
  final int nexusId;
}

/// 本地模组「一键查更新」与「缺失前置一键体检」核心服务
class LocalModHealthService {
  /// 常见星露谷 SMAPI 核心前置与大型扩展权威字典（UniqueID 小写 -> 显示名 + Nexus ID）
  static const Map<String, KnownDependencyInfo> knownDependencies = {
    'pathoschild.contentpatcher': KnownDependencyInfo('Content Patcher', 1915),
    'spacechase0.spacecore': KnownDependencyInfo('SpaceCore', 1348),
    'spacechase0.genericmodconfigmenu':
        KnownDependencyInfo('Generic Mod Config Menu', 5098),
    'esca.farmtypemanager': KnownDependencyInfo('Farm Type Manager (FTM)', 3231),
    'peacefulend.alternativetextures':
        KnownDependencyInfo('Alternative Textures', 9246),
    'peacefulend.fashionsense': KnownDependencyInfo('Fashion Sense', 9969),
    'spacechase0.jsonassets': KnownDependencyInfo('Json Assets', 1720),
    'digus.mailframeworkmod': KnownDependencyInfo('Mail Framework Mod', 1536),
    'cherry.shoptileframework':
        KnownDependencyInfo('Shop Tile Framework', 5005),
    'peacefulend.customcompanions':
        KnownDependencyInfo('Custom Companions', 8626),
    'cherry.expandedpreconditionsutility':
        KnownDependencyInfo('Expanded Preconditions Utility', 6529),
    'esca.customnpcexclusions':
        KnownDependencyInfo('Custom NPC Exclusions', 7089),
    'aedenthorn.extramaplayers': KnownDependencyInfo('Extra Map Layers', 9633),
    'sophie.calcifer': KnownDependencyInfo('Calcifer', 21156),
    'selph.extramachineconfig':
        KnownDependencyInfo('Extra Machine Config', 21709),
    'digus.producerframeworkmod':
        KnownDependencyInfo('Producer Framework Mod', 4970),
    'spacechase0.dynamicgameassets':
        KnownDependencyInfo('Dynamic Game Assets', 9365),
    'platonymous.toolkit': KnownDependencyInfo('PyTK (Toolkit)', 1726),
    'platonymous.tmxloader': KnownDependencyInfo('TMXLoader', 1820),
    'purrplingcat.questframework': KnownDependencyInfo('Quest Framework', 6414),
    'flashshifter.stardewvalleyexpandedcp':
        KnownDependencyInfo('Stardew Valley Expanded (SVE)', 3753),
    'flashshifter.svec':
        KnownDependencyInfo('Stardew Valley Expanded (SVE)', 3753),
    'rafseazz.rsvcp': KnownDependencyInfo('Ridgeside Village', 7286),
    'lemurkat.eastscarpe.cp': KnownDependencyInfo('East Scarp', 5787),
    'lemurkat.eastscarp.cp': KnownDependencyInfo('East Scarp', 5787),
    'cornucopia.morecrops':
        KnownDependencyInfo('Cornucopia - More Crops', 19508),
    'cornucopia.moreflowers':
        KnownDependencyInfo('Cornucopia - More Flowers', 20290),
    'cornucopia.artisanmachines':
        KnownDependencyInfo('Cornucopia - Artisan Machines', 20461),
    'pathoschild.automate': KnownDependencyInfo('Automate', 1063),
    'pathoschild.tractormod': KnownDependencyInfo('Tractor Mod', 1401),
    'pathoschild.lookupanything': KnownDependencyInfo('Lookup Anything', 541),
    'pathoschild.chestsanywhere': KnownDependencyInfo('Chests Anywhere', 518),
    'unlockable.bundles': KnownDependencyInfo('Unlockable Bundles', 16562),
    'dlx.bundles': KnownDependencyInfo('Unlockable Bundles', 16562),
    'mushymato.bushbloommod': KnownDependencyInfo('Bush Bloom Mod', 11264),
    'aedenthorn.customfixeddialogue':
        KnownDependencyInfo('Custom Fixed Dialogue', 5622),
    'tlitookilakin.aerocore': KnownDependencyInfo('AeroCore', 11177),
    'bcmpinc.stardewhack': KnownDependencyInfo('StardewHack', 3213),
    'mistyspring.itemextensions':
        KnownDependencyInfo('Item Extensions', 20357),
    'leclair.bettercrafting': KnownDependencyInfo('Better Crafting', 11115),
    'mushymato.centralstation': KnownDependencyInfo('Central Station', 26525),
    'pathoschild.centralstation': KnownDependencyInfo('Central Station', 26525),
    'mushymato.spawningpool': KnownDependencyInfo('Spawning Pool', 25000),
    'spacechase0.customnpcfixes':
        KnownDependencyInfo('Custom NPC Fixes', 3849),
    'spacechase0.biggerbackpack': KnownDependencyInfo('Bigger Backpack', 1845),
    'superaardvark.antiSocial': KnownDependencyInfo('AntiSocial NPCs', 5371),
    'superaardvark.antisocial': KnownDependencyInfo('AntiSocial NPCs', 5371),
    'sinz.projectiles': KnownDependencyInfo('Projectiles', 0),
    'mizzion.customtokens': KnownDependencyInfo('Custom Tokens', 0),
    'cantorsdust.allprofessions': KnownDependencyInfo('All Professions', 174),
    'atravita.atrashared': KnownDependencyInfo('AtraCore', 12932),
    'atravita.atracore': KnownDependencyInfo('AtraCore', 12932),
    'bouhm.npcMapLocations': KnownDependencyInfo('NPC Map Locations', 239),
    'bouhm.npcmaplocations': KnownDependencyInfo('NPC Map Locations', 239),
  };

  /// 不应报错的 SMAPI 自身内置伪依赖与官方捆绑组件标识
  static const Set<String> _builtInFrameworkIds = {
    'smapi',
    'pathoschild.smapi',
    'stardewvalley',
    'concernedape.stardewvalley',
    'smapi.consolecommands',
    'smapi.savebackup',
    'smapi.errorhandler',
    'pathoschild.consolecommands',
    'pathoschild.savebackup',
    'pathoschild.errorhandler',
  };

  /// 解析 SMAPI / SemVer 版本号为可比较的结构（数字段 + 是否预发布 + 预发布标签）
  static ({List<int> nums, String pre})? _parseVersion(String raw) {
    final cleaned = raw
        .trim()
        .replaceFirst(RegExp(r'^[vV]\s*'), '')
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty || cleaned == '-') return null;

    // 兼容 "1.15.11-beta.2"、"1.6.0-unofficial.3"、"2.9.1+build" 等常见写法
    final noBuild = cleaned.split('+').first;
    final dashIdx = noBuild.indexOf('-');
    final mainPart = dashIdx >= 0 ? noBuild.substring(0, dashIdx) : noBuild;
    final prePart =
        dashIdx >= 0 ? noBuild.substring(dashIdx + 1).toLowerCase() : '';

    final numMatches = RegExp(r'\d+').allMatches(mainPart).toList();
    if (numMatches.isEmpty) return null;
    final nums = numMatches
        .map((m) => int.tryParse(m.group(0)!) ?? 0)
        .toList();
    return (nums: nums, pre: prePart);
  }

  /// 精准判断远端 N 网版本是否严格新于本地安装版本（兼容 1.6 vs 1.6.0、alpha/beta/unofficial、v 前缀）
  static bool isRemoteVersionNewer(String remoteVersion, String localVersion) {
    final r = _parseVersion(remoteVersion);
    final l = _parseVersion(localVersion);
    if (r == null || l == null) return false;

    final maxLen = math.max(r.nums.length, l.nums.length);
    for (int i = 0; i < maxLen; i++) {
      final rv = i < r.nums.length ? r.nums[i] : 0;
      final lv = i < l.nums.length ? l.nums[i] : 0;
      if (rv != lv) return rv > lv;
    }

    // 主版本号完全相等时：正式版 > 预发布版（如 1.6.0 > 1.6.0-beta.2）
    if (r.pre.isEmpty && l.pre.isNotEmpty) return true;
    if (r.pre.isNotEmpty && l.pre.isEmpty) return false;
    if (r.pre == l.pre) return false;

    // 同为预发布版时，比较末尾数字或字典序（如 beta.3 > beta.2）
    final rPreNums = RegExp(r'\d+').allMatches(r.pre).map((m) => int.parse(m.group(0)!)).toList();
    final lPreNums = RegExp(r'\d+').allMatches(l.pre).map((m) => int.parse(m.group(0)!)).toList();
    final rPrefix = r.pre.replaceAll(RegExp(r'[\d.\-_]+'), '');
    final lPrefix = l.pre.replaceAll(RegExp(r'[\d.\-_]+'), '');
    if (rPrefix == lPrefix && rPreNums.isNotEmpty && lPreNums.isNotEmpty) {
      final mLen = math.max(rPreNums.length, lPreNums.length);
      for (int i = 0; i < mLen; i++) {
        final rv = i < rPreNums.length ? rPreNums[i] : 0;
        final lv = i < lPreNums.length ? lPreNums[i] : 0;
        if (rv != lv) return rv > lv;
      }
      return false;
    }
    return r.pre.compareTo(l.pre) > 0;
  }

  /// 对比本地模组列表与批量拉回的 N 网远端版本信息，返回「确实存在更新版本」的映射（folderName -> 更新信息）
  static Map<String, LocalModUpdateInfo> computeAvailableUpdates({
    required List<LocalModHealthInput> localMods,
    required Map<
            int,
            ({
              int modId,
              String name,
              String version,
              String categoryName,
              DateTime? updatedAt,
            })>
        remoteBriefs,
  }) {
    final updates = <String, LocalModUpdateInfo>{};
    for (final mod in localMods) {
      if (mod.effectiveNexusId <= 0) continue;
      final remote = remoteBriefs[mod.effectiveNexusId];
      if (remote == null || remote.version.isEmpty) continue;
      if (isRemoteVersionNewer(remote.version, mod.version)) {
        updates[mod.folderName] = LocalModUpdateInfo(
          folderName: mod.folderName,
          nexusId: mod.effectiveNexusId,
          localVersion: mod.version,
          remoteVersion: remote.version,
          remoteName: remote.name,
          remoteUpdatedAt: remote.updatedAt,
        );
      }
    }
    return updates;
  }

  /// 将 UniqueID（如 `SpaceChase0.GenericModConfigMenu`）提取为人类可读或可去 N 网检索的友好名称
  static String friendlyNameForUniqueId(String uniqueId) {
    final clean = uniqueId.trim();
    final known = knownDependencies[clean.toLowerCase()];
    if (known != null) return known.displayName;
    final parts = clean.split('.').where((s) => s.trim().isNotEmpty).toList();
    var tail = parts.length >= 2 ? parts.sublist(1).join(' ') : clean;
    // 拆分驼峰命名（如 ExtraMachineConfig -> Extra Machine Config）
    tail = tail
        .replaceAllMapped(
          RegExp(r'([a-z])([A-Z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAll(RegExp(r'[_\-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return tail.isNotEmpty ? tail : clean;
  }

  /// 查询 UniqueID 是否在权威前置字典中有已知精确 Nexus ID
  static int? knownNexusIdForUniqueId(String uniqueId) {
    final info = knownDependencies[uniqueId.trim().toLowerCase()];
    if (info != null && info.nexusId > 0) return info.nexusId;
    return null;
  }

  /// 对整份本地模组列表执行「必选前置依赖体检」：
  /// 仅检查已启用模组的 ContentPackFor 与 IsRequired != false 依赖，区分「前置未安装」与「前置本地已禁用」。
  static Map<String, ModDependencyAuditEntry> auditMissingDependencies(
    List<LocalModHealthInput> mods,
  ) {
    final enabledUidSet = <String>{};
    final disabledUidToMod = <String, LocalModHealthInput>{};

    for (final m in mods) {
      final uids = <String>{
        if (m.uniqueId.trim().isNotEmpty) m.uniqueId.trim().toLowerCase(),
        ...m.allUniqueIds
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty),
      };
      if (m.enabled) {
        enabledUidSet.addAll(uids);
      } else {
        for (final u in uids) {
          disabledUidToMod.putIfAbsent(u, () => m);
        }
      }
    }

    final result = <String, ModDependencyAuditEntry>{};
    for (final m in mods) {
      if (!m.enabled || m.requiredDependencyUniqueIds.isEmpty) continue;

      final selfUids = <String>{
        if (m.uniqueId.trim().isNotEmpty) m.uniqueId.trim().toLowerCase(),
        ...m.allUniqueIds.map((e) => e.trim().toLowerCase()),
      };

      final issues = <MissingDependencyIssue>[];
      final seenDep = <String>{};

      for (final rawDep in m.requiredDependencyUniqueIds) {
        final dep = rawDep.trim();
        final depLower = dep.toLowerCase();
        if (depLower.isEmpty || !seenDep.add(depLower)) continue;
        if (_builtInFrameworkIds.contains(depLower)) continue;
        if (selfUids.contains(depLower)) continue;
        if (enabledUidSet.contains(depLower)) continue;

        final disabledProvider = disabledUidToMod[depLower];
        if (disabledProvider != null) {
          issues.add(
            MissingDependencyIssue(
              requiredUniqueId: dep,
              friendlyName: friendlyNameForUniqueId(dep),
              kind: MissingDepKind.disabledLocally,
              knownNexusId: disabledProvider.effectiveNexusId > 0
                  ? disabledProvider.effectiveNexusId
                  : knownNexusIdForUniqueId(dep),
              disabledFolderName: disabledProvider.folderName,
              disabledModName: disabledProvider.name,
            ),
          );
        } else {
          issues.add(
            MissingDependencyIssue(
              requiredUniqueId: dep,
              friendlyName: friendlyNameForUniqueId(dep),
              kind: MissingDepKind.notInstalled,
              knownNexusId: knownNexusIdForUniqueId(dep),
            ),
          );
        }
      }

      if (issues.isNotEmpty) {
        result[m.folderName] = ModDependencyAuditEntry(
          folderName: m.folderName,
          modName: m.name,
          issues: issues,
        );
      }
    }

    return result;
  }
}
