import 'dart:math' as math;
import '../models/mod_models.dart';

/// 供本地模组更新检测与前置依赖体检使用的轻量快照
class LocalModHealthInput {
  const LocalModHealthInput({
    required this.folderName,
    required this.name,
    required this.version,
    required this.uniqueId,
    required this.effectiveNexusId,
    required this.enabled,
    this.manifestNexusId,
    this.updateKeys = const [],
    this.allUniqueIds = const [],
    this.requiredDependencyUniqueIds = const [],
  });

  final String folderName;
  final String name;
  final String version;
  final String uniqueId;
  final int effectiveNexusId;

  /// 作者在 manifest.json 的 UpdateKeys 中亲自写明的 Nexus ID（为 null 时回退兼容 effectiveNexusId；为 0 表示 manifest 未写明 UpdateKeys）
  final int? manifestNexusId;

  /// 作者在 manifest.json 中声明的完整原始 UpdateKeys（如 `["Nexus:3753@GrampletonFields"]`）
  final List<String> updateKeys;
  final bool enabled;
  final List<String> allUniqueIds;
  final List<String> requiredDependencyUniqueIds;

  /// 供查更新使用的权威 Nexus ID（仅当 manifest 明确声明或未传 manifestNexusId 时采用，避免模糊猜出的 ID 误报）
  int get authoritativeNexusId => manifestNexusId ?? effectiveNexusId;

  /// 是否声明了带 `@subkey` 的子包 UpdateKey（如 `Nexus:3753@GrampletonFields`，不能盲目对比 N 网主页面版本号）
  bool get hasSubkeyUpdateKey =>
      updateKeys.any((k) => k.contains('@'));
}

/// SMAPI 官方更新检测接口（https://smapi.io/api/v3.0/mods）针对单个 UniqueID 返回的权威结果
class SmapiOfficialUpdateResult {
  const SmapiOfficialUpdateResult({
    required this.uniqueId,
    required this.authoritative,
    this.suggestedVersion,
    this.updateUrl,
  });

  final String uniqueId;

  /// 是否为无错误的有效校验结果（为 true 且 suggestedVersion == null 时，代表 SMAPI 官方明确判定已是最新）
  final bool authoritative;
  final String? suggestedVersion;
  final String? updateUrl;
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

  /// 规范解析 manifest.json 中的 Version 字段（兼容字符串与 SMAPI 对象格式 `{"MajorVersion":1,"MinorVersion":2,"PatchVersion":0}`）
  static String normalizeManifestVersion(dynamic raw) {
    if (raw == null) return '-';
    if (raw is Map) {
      int readIntCi(String key) {
        final kl = key.toLowerCase();
        for (final entry in raw.entries) {
          if (entry.key.toString().toLowerCase() == kl) {
            return int.tryParse(entry.value?.toString() ?? '') ?? 0;
          }
        }
        return 0;
      }

      String readStrCi(String key) {
        final kl = key.toLowerCase();
        for (final entry in raw.entries) {
          if (entry.key.toString().toLowerCase() == kl) {
            return (entry.value ?? '').toString().trim();
          }
        }
        return '';
      }

      final major = readIntCi('MajorVersion');
      final minor = readIntCi('MinorVersion');
      final patch = readIntCi('PatchVersion');
      final pre = readStrCi('PrereleaseTag');
      final core = '$major.$minor.$patch';
      return pre.isNotEmpty ? '$core-$pre' : core;
    }
    final s = raw.toString().trim();
    return s.isNotEmpty ? s : '-';
  }

  /// 判断两个版本号在规范化后是否相等（例如 `v1.6` 与 `1.6.0` 视为相同版本）
  static bool isSameVersion(String a, String b) {
    final pa = _parseVersion(a);
    final pb = _parseVersion(b);
    if (pa == null || pb == null) {
      return a.trim().toLowerCase() == b.trim().toLowerCase();
    }
    final maxLen = math.max(pa.nums.length, pb.nums.length);
    for (int i = 0; i < maxLen; i++) {
      final av = i < pa.nums.length ? pa.nums[i] : 0;
      final bv = i < pb.nums.length ? pb.nums[i] : 0;
      if (av != bv) return false;
    }
    return pa.pre == pb.pre;
  }

  /// 识别明显属于同 MOD 附属/可选/兼容/移动端分支包的名称特征
  static final RegExp _optionalAddonNameReg = RegExp(
    r'(animal\s+husbandry|compat(?:ibility)?\s*patch|visuals?\s*only|'
    r'smapi\s*mobile|android\s*(?:only|version|fix)|'
    r'\b(?:addon|add-on|patch|patches|portrait|portraits|sve|rsv|es|ftm|at)\b|'
    r'肖像|兼容补丁|手机版|畜牧)',
    caseSensitive: false,
  );

  /// 对比本地模组列表与 SMAPI 官方接口 + N 网远端版本信息，返回「确实存在更新版本」的映射（folderName -> 更新信息）。
  /// 核心防误报机制：
  /// 1. 优先采信 SMAPI 官方 `smapi.io/api/v3.0/mods` 权威结论（自带社区人工纠错映射）；
  /// 2. 严格排除无 `UpdateKeys` 的模糊猜 ID 模组与带 `@subkey` 子键的附属包盲比主页面版本；
  /// 3. 同 Nexus ID 下若本地已有最高版本主包追平/超过远端，同组其余低版本号可选/兼容补丁绝不误报；
  /// 4. 即使同 Nexus ID 主包确实有新版，也只提示主文件夹，不把旁边的 Animal Husbandry / Visuals Only 等可选补丁一起炸出来。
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
    Map<String, SmapiOfficialUpdateResult> smapiOfficialResults = const {},
  }) {
    // 1. 统计每个权威 Nexus ID 在本地已装模组中的最高版本号（用于过滤同页附属可选包）
    final maxVersionByNexusId = <int, String>{};
    final countByNexusId = <int, int>{};
    for (final mod in localMods) {
      final nid = mod.authoritativeNexusId;
      if (nid <= 0) continue;
      countByNexusId[nid] = (countByNexusId[nid] ?? 0) + 1;
      final prev = maxVersionByNexusId[nid];
      if (prev == null || isRemoteVersionNewer(mod.version, prev)) {
        maxVersionByNexusId[nid] = mod.version;
      }
    }

    final updates = <String, LocalModUpdateInfo>{};
    for (final mod in localMods) {
      final uidLower = mod.uniqueId.trim().toLowerCase();
      final nid = mod.authoritativeNexusId;
      final remote = nid > 0 ? remoteBriefs[nid] : null;
      final smapiRes =
          uidLower.isNotEmpty ? smapiOfficialResults[uidLower] : null;

      // 优先采信 SMAPI 官方权威校验结论
      if (smapiRes != null && smapiRes.authoritative) {
        final suggested = (smapiRes.suggestedVersion ?? '').trim();
        if (suggested.isEmpty || !isRemoteVersionNewer(suggested, mod.version)) {
          // SMAPI 官方明确判定已是最新（或已在官方元数据表纠正作者错标版本号），直接跳过
          continue;
        }
        // 即使 SMAPI 报了更新，若与本地已装同 Nexus ID 主包冲突（可选附属包混用主 UpdateKey），仍做同组去重
        if (nid > 0 && (countByNexusId[nid] ?? 0) > 1) {
          final groupMax = maxVersionByNexusId[nid] ?? mod.version;
          if (!isRemoteVersionNewer(suggested, groupMax)) {
            continue;
          }
          if (isRemoteVersionNewer(groupMax, mod.version)) {
            continue;
          }
        }
        final resolvedId = nid > 0
            ? nid
            : _extractNexusIdFromUrl(smapiRes.updateUrl ?? '') ??
                mod.effectiveNexusId;
        updates[mod.folderName] = LocalModUpdateInfo(
          folderName: mod.folderName,
          nexusId: resolvedId,
          localVersion: mod.version,
          remoteVersion: suggested,
          remoteName: remote?.name ?? mod.name,
          remoteUpdatedAt: remote?.updatedAt,
        );
        continue;
      }

      // 回退路径：无 SMAPI 权威结果时，基于作者亲自声明的 Nexus UpdateKey 与 N 网版本谨慎比对
      if (nid <= 0 || mod.hasSubkeyUpdateKey) continue;
      if (remote == null || remote.version.isEmpty) continue;
      if (!isRemoteVersionNewer(remote.version, mod.version)) continue;

      // 同 Nexus ID 存在多个本地文件夹时（主包 + 可选补丁 / 畜牧兼容 / 肖像包）：
      // 若主包本身已是最新版，或当前文件夹只是低版本附属包，绝不拿主页面版本误报！
      if ((countByNexusId[nid] ?? 0) > 1) {
        final groupMax = maxVersionByNexusId[nid] ?? mod.version;
        if (!isRemoteVersionNewer(remote.version, groupMax)) {
          continue;
        }
        if (isRemoteVersionNewer(groupMax, mod.version)) {
          continue;
        }
      }

      updates[mod.folderName] = LocalModUpdateInfo(
        folderName: mod.folderName,
        nexusId: nid,
        localVersion: mod.version,
        remoteVersion: remote.version,
        remoteName: remote.name,
        remoteUpdatedAt: remote.updatedAt,
      );
    }
    return updates;
  }

  /// 二次核验：结合 N 网真实在架文件列表（modFiles）彻底剔除以下假更新：
  /// 1. 网页顶部 `page_ver` 与真实 `MAIN` 文件不一致（如作者改了页面版本号但未传新文件，或写错版本号）；
  /// 2. 用户装的是该 MOD 的独立可选文件 / 手机特供版 / 兼容补丁（其版本号已等于 N 网当前在架某文件版本，早已是最新）。
  static Map<String, LocalModUpdateInfo> verifyUpdatesAgainstModFiles({
    required Map<String, LocalModUpdateInfo> candidates,
    required Map<String, LocalModHealthInput> modsByFolder,
    required Map<int, List<ModFile>> modFilesByNexusId,
  }) {
    if (candidates.isEmpty) return candidates;
    final verified = <String, LocalModUpdateInfo>{};

    candidates.forEach((folder, info) {
      final files = modFilesByNexusId[info.nexusId];
      if (files == null || files.isEmpty) {
        verified[folder] = info;
        return;
      }

      // 只看当前有效在架文件（排除历史归档 OLD_VERSION / ARCHIVED / REMOVED）
      final activeFiles = files.where((f) {
        final c = f.category.toUpperCase();
        return c == 'MAIN' ||
            c == 'UPDATE' ||
            c == 'OPTIONAL' ||
            c == 'MISCELLANEOUS';
      }).toList();
      if (activeFiles.isEmpty) {
        verified[folder] = info;
        return;
      }

      final mainFiles = activeFiles
          .where((f) => f.category.toUpperCase() == 'MAIN')
          .toList();
      final mod = modsByFolder[folder];
      final localVer = mod?.version ?? info.localVersion;
      final localHay = '${mod?.name ?? ''} ${mod?.folderName ?? ''}';

      // 1. 找出真实在架 MAIN 文件中的最高版本号（若无 MAIN 则看全部在架文件）
      final primaryPool = mainFiles.isNotEmpty ? mainFiles : activeFiles;
      String? highestMainVer;
      DateTime? highestMainDate;
      for (final f in primaryPool) {
        final fv = f.version.trim();
        if (fv.isEmpty) continue;
        if (highestMainVer == null || isRemoteVersionNewer(fv, highestMainVer)) {
          highestMainVer = fv;
          if (f.uploadedTimestamp > 0) {
            highestMainDate = DateTime.fromMillisecondsSinceEpoch(
              f.uploadedTimestamp * 1000,
              isUtc: true,
            );
          }
        }
      }

      // 2. 若真实 MAIN 文件中压根没有比本地更新的版本（纯属 N 网页面标题写高了），直接淘汰！
      if (highestMainVer != null &&
          !isRemoteVersionNewer(highestMainVer, localVer)) {
        return;
      }

      // 3. 若本地版本号已经精准匹配某个在架非旧版文件（例如可选包 1.0.1、手机版 2.8.0、特定分支主包），
      // 且该文件确实是一个独立变体/可选文件，说明用户装的这个分支就是最新版，直接淘汰！
      final matchingActiveFiles = activeFiles
          .where((f) => f.version.trim().isNotEmpty && isSameVersion(f.version, localVer))
          .toList();
      if (matchingActiveFiles.isNotEmpty) {
        final hasOptionalOrAltMatch = matchingActiveFiles.any((f) {
          final cat = f.category.toUpperCase();
          if (cat == 'OPTIONAL' || cat == 'MISCELLANEOUS') return true;
          // 多个 MAIN 文件并存（如 PC 版 + SMAPI MOBILE 手机版、或 1.5 / 1.6 双分支）
          if (cat == 'MAIN' && mainFiles.length > 1) return true;
          return false;
        });
        if (hasOptionalOrAltMatch) {
          return;
        }
      }

      // 4. 若本地 MOD 名称明显是可选补丁/兼容包/手机版，且与某在架可选文件名称高度吻合、该可选文件不高于本地版本，淘汰！
      if (_optionalAddonNameReg.hasMatch(localHay)) {
        final optFiles = activeFiles
            .where((f) => f.category.toUpperCase() != 'MAIN')
            .toList();
        if (optFiles.isNotEmpty &&
            optFiles.every(
              (f) =>
                  f.version.trim().isEmpty ||
                  !isRemoteVersionNewer(f.version, localVer),
            )) {
          return;
        }
      }

      // 5. 校正最终显示的新版本号为真实 MAIN 文件最高版本（避免显示网页错标版本）
      final effectiveRemoteVer =
          (highestMainVer != null && isRemoteVersionNewer(highestMainVer, localVer))
              ? highestMainVer
              : info.remoteVersion;
      verified[folder] = LocalModUpdateInfo(
        folderName: info.folderName,
        nexusId: info.nexusId,
        localVersion: localVer,
        remoteVersion: effectiveRemoteVer,
        remoteName: info.remoteName,
        remoteUpdatedAt: highestMainDate ?? info.remoteUpdatedAt,
      );
    });

    return verified;
  }

  static int? _extractNexusIdFromUrl(String url) {
    final m = RegExp(r'nexusmods\.com/stardewvalley/mods/(\d+)', caseSensitive: false)
        .firstMatch(url);
    return m != null ? int.tryParse(m.group(1)!) : null;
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
