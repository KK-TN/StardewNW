import 'package:flutter/painting.dart';

// 星露谷NW 核心数据模型定义

/// N 网 MOD 列表排序方式
enum ModSortOption {
  endorsements('热门赞赏', 'endorsements', 'DESC'),
  downloads('最多下载', 'downloads', 'DESC'),
  updatedAt('最近更新', 'updatedAt', 'DESC'),
  createdAtNewest('最新发布', 'createdAt', 'DESC'),
  createdAtOldest('经典老模组', 'createdAt', 'ASC');

  const ModSortOption(this.label, this.graphqlField, this.direction);

  /// 中文显示名称
  final String label;

  /// GraphQL 排序字段
  final String graphqlField;

  /// 排序方向（ASC / DESC）
  final String direction;
}

/// 归拢后的中文大类定义（映射到 N 网真实原始分类名称）
class ModCategoryGroup {
  const ModCategoryGroup({
    required this.id,
    required this.label,
    required this.iconName,
    required this.nexusCategories,
  });

  final String id;
  final String label;
  final String iconName;
  final List<String> nexusCategories;

  /// 全部大类配置表（基于 N 网星露谷分区实测 26 个真实分类归拢）
  static const List<ModCategoryGroup> allGroups = [
    ModCategoryGroup(
      id: 'all',
      label: '全部',
      iconName: 'apps',
      nexusCategories: [],
    ),
    ModCategoryGroup(
      id: 'expansions',
      label: '扩展与剧情',
      iconName: 'explore',
      nexusCategories: [
        'Expansions',
        'Locations',
        'New Characters',
        'Dialogue',
        'Events',
      ],
    ),
    ModCategoryGroup(
      id: 'visuals',
      label: '画面与美化',
      iconName: 'palette',
      nexusCategories: [
        'Visuals and Graphics',
        'User Interface',
        'Buildings',
        'Furniture',
        'Interiors',
        'Audio',
      ],
    ),
    ModCategoryGroup(
      id: 'characters',
      label: '人物与肖像',
      iconName: 'face',
      nexusCategories: [
        'Portraits',
        'Characters',
        'Clothing',
        'Player',
      ],
    ),
    ModCategoryGroup(
      id: 'gameplay',
      label: '实用与玩法',
      iconName: 'build',
      nexusCategories: [
        'Gameplay Mechanics',
        'Cheats',
        'Fishing',
        'Crafting',
      ],
    ),
    ModCategoryGroup(
      id: 'farm',
      label: '农场与物产',
      iconName: 'agriculture',
      nexusCategories: [
        'Maps',
        'Crops',
        'Items',
        'Livestock and Animals',
        'Pets / Horses',
      ],
    ),
    ModCategoryGroup(
      id: 'tools',
      label: '前置与工具',
      iconName: 'extension',
      nexusCategories: [
        'Modding Tools',
      ],
    ),
    ModCategoryGroup(
      id: 'misc',
      label: '其他综合',
      iconName: 'category',
      nexusCategories: [
        'Miscellaneous',
      ],
    ),
  ];

  /// 将 N 网英文原始分类名转换为中文显示名
  static String translateRawCategory(String raw) {
    const map = {
      'Gameplay Mechanics': '玩法机制',
      'Characters': '角色相关',
      'Portraits': '人物肖像',
      'Visuals and Graphics': '画面视觉',
      'Items': '物品道具',
      'Dialogue': '对话剧情',
      'Miscellaneous': '综合其他',
      'Livestock and Animals': '牲畜动物',
      'Furniture': '家具装饰',
      'User Interface': '界面美化',
      'Maps': '农场地图',
      'New Characters': '新增角色',
      'Clothing': '服装外观',
      'Buildings': '建筑外观',
      'Crafting': '合成制作',
      'Crops': '农作物',
      'Expansions': '大型扩展',
      'Pets / Horses': '宠物与马匹',
      'Events': '剧情事件',
      'Modding Tools': '前置与工具',
      'Cheats': '便捷修改',
      'Fishing': '钓鱼相关',
      'Player': '主角外观',
      'Audio': '音效音乐',
      'Locations': '新增地点',
      'Interiors': '室内装修',
    };
    return map[raw] ?? (raw.isEmpty ? '未分类' : raw);
  }
}

/// SMAPI 兼容性状态枚举
enum SmapiCompatStatus {
  compatible('1.6 兼容', '已确认兼容最新版 SMAPI / 1.6'),
  unofficial('需非官方版', '官方版已失效，但存在社区非官方修复版'),
  workaround('需手动处理', '存在已知小问题，按说明处理后可用'),
  broken('已失效', '当前版本已不兼容，暂不可用'),
  abandoned('已停更', '作者已放弃维护或功能已并入游戏本体'),
  unknown('待确认', 'SMAPI 官方兼容库暂未收录（通常纯内容包可尝试）');

  const SmapiCompatStatus(this.shortLabel, this.defaultHint);

  final String shortLabel;
  final String defaultHint;
}

/// 平台适配状态（区分 PC 端与安卓 SMAPI 手机端可用性）
enum ModPlatformSupport {
  pcAndAndroid(
    'PC+手机',
    'PC+手机通用',
    '电脑端与安卓 SMAPI 手机端均可正常使用',
  ),
  androidCaution(
    '手机慎装',
    '含代码·手机慎装',
    '含 C# 代码插件（.dll），PC 端正常；安卓手机端暂未列入实测白名单，可能报错或缺少按键适配',
  ),
  pcOnly(
    '仅限PC',
    '仅限 PC 端',
    '已确认不兼容安卓手机端或仅支持桌面环境，手机端强装大概率报错',
  );

  const ModPlatformSupport(
    this.compactLabel,
    this.fullLabel,
    this.defaultHint,
  );

  final String compactLabel;
  final String fullLabel;
  final String defaultHint;
}

/// SMAPI 单条兼容性信息（含 1.6 兼容状态与 PC/手机端适配判定）
class SmapiCompatibility {
  const SmapiCompatibility({
    required this.nexusId,
    required this.status,
    required this.summary,
    this.unofficialUrl,
    this.unofficialVersion,
    this.isCodeMod = false,
    this.warnings = const [],
    this.platformSupport = ModPlatformSupport.pcAndAndroid,
    this.platformReason = '',
  });

  final int nexusId;
  final SmapiCompatStatus status;
  final String summary;
  final String? unofficialUrl;
  final String? unofficialVersion;

  /// 是否属于含 C# .dll 代码插件的 SMAPI 模组（区别于纯内容包）
  final bool isCodeMod;

  /// 官方兼容库标注的平台/环境警告
  final List<String> warnings;

  /// PC 端与安卓手机端适配判定结果
  final ModPlatformSupport platformSupport;

  /// 平台适配判定的中文说明依据
  final String platformReason;
}

/// 前置依赖 MOD 项
class ModRequirement {
  const ModRequirement({
    required this.modId,
    required this.modName,
    required this.notes,
    required this.url,
    required this.externalRequirement,
  });

  /// 若为站内前置则有对应 Nexus Mod ID，站外前置则为 null
  final int? modId;
  final String modName;
  final String notes;
  final String url;
  final bool externalRequirement;

  factory ModRequirement.fromJson(Map<String, dynamic> json) {
    final rawModId = json['modId'];
    final parsedId = rawModId == null ? null : int.tryParse(rawModId.toString());
    return ModRequirement(
      modId: parsedId,
      modName: (json['modName'] ?? '未知前置').toString(),
      notes: (json['notes'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      externalRequirement: json['externalRequirement'] == true,
    );
  }
}

/// MOD 可下载文件信息
class ModFile {
  const ModFile({
    required this.fileId,
    required this.name,
    required this.version,
    required this.category,
    required this.sizeInBytes,
    required this.uploadedTimestamp,
    required this.description,
    required this.uri,
    required this.isPrimary,
  });

  final int fileId;
  final String name;
  final String version;
  final String category;
  final int sizeInBytes;
  final int uploadedTimestamp;
  final String description;
  final String uri;
  final bool isPrimary;

  /// 文件类型中文标签
  String get categoryLabel {
    switch (category.toUpperCase()) {
      case 'MAIN':
        return '主文件';
      case 'UPDATE':
        return '更新补丁';
      case 'OPTIONAL':
        return '可选文件';
      case 'MISCELLANEOUS':
        return '杂项文件';
      case 'OLD_VERSION':
        return '历史版本';
      default:
        return category;
    }
  }

  /// 是否属于归档/已移除的无效文件
  bool get isHiddenCategory {
    final upper = category.toUpperCase();
    return upper == 'REMOVED' || upper == 'ARCHIVED';
  }

  /// 格式化文件大小显示
  String get formattedSize {
    if (sizeInBytes <= 0) return '未知大小';
    if (sizeInBytes < 1024) return '$sizeInBytes B';
    if (sizeInBytes < 1024 * 1024) {
      return '${(sizeInBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeInBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  factory ModFile.fromJson(Map<String, dynamic> json) {
    return ModFile(
      fileId: int.tryParse(json['fileId']?.toString() ?? '') ?? 0,
      name: (json['name'] ?? '未命名文件').toString(),
      version: (json['version'] ?? '').toString(),
      category: (json['category'] ?? 'MAIN').toString(),
      sizeInBytes: int.tryParse(json['sizeInBytes']?.toString() ?? '') ?? 0,
      uploadedTimestamp: int.tryParse(json['date']?.toString() ?? '') ?? 0,
      description: (json['description'] ?? '').toString(),
      uri: (json['uri'] ?? '').toString(),
      isPrimary: json['primary'] == 1 || json['primary'] == true,
    );
  }
}

/// N 网点赞（Endorse）同步结果
class ModEndorseResult {
  const ModEndorseResult({
    required this.success,
    required this.endorsed,
    required this.message,
    this.errorCode,
  });

  final bool success;
  final bool endorsed;
  final String message;
  final String? errorCode;

  /// 将 N 网各端（REST v1 / GraphQL v2 / 网页接口）返回的英文错误统一映射为清晰中文提示
  static ModEndorseResult fromRawError(String raw, {required bool targetEndorse}) {
    final lower = raw.toLowerCase();
    if (lower.contains('not_logged_in') ||
        lower.contains('unauthenticated') ||
        lower.contains('must be logged in') ||
        lower.contains('401') ||
        lower.contains('sign in')) {
      return ModEndorseResult(
        success: false,
        endorsed: !targetEndorse,
        errorCode: 'not_logged_in',
        message: 'N 网登录状态已失效，请先在「我的」重新登录 N 网账号后再点赞。',
      );
    }
    if (lower.contains('too_soon') ||
        lower.contains('15 minute') ||
        lower.contains('wait 15')) {
      return ModEndorseResult(
        success: false,
        endorsed: !targetEndorse,
        errorCode: 'too_soon',
        message: '按 N 网官方防刷规则，下载该 MOD 满 15 分钟后才能给作者点赞，稍后再来点吧！',
      );
    }
    if (lower.contains('not_downloaded') ||
        lower.contains('must download') ||
        lower.contains('have not downloaded') ||
        lower.contains("haven't downloaded") ||
        lower.contains('download this mod')) {
      return ModEndorseResult(
        success: false,
        endorsed: !targetEndorse,
        errorCode: 'not_downloaded',
        message: 'N 网官方规则要求先下载过该 MOD（并等待 15 分钟）才能同步点赞给作者。',
      );
    }
    if (lower.contains('own_mod') ||
        lower.contains('own file') ||
        lower.contains('cannot endorse your own')) {
      return ModEndorseResult(
        success: false,
        endorsed: !targetEndorse,
        errorCode: 'own_mod',
        message: '不能给自己发布的 MOD 点赞哦。',
      );
    }
    if (lower.contains('cf_challenge')) {
      return ModEndorseResult(
        success: false,
        endorsed: !targetEndorse,
        errorCode: 'cf_challenge',
        message: '当前节点触发了 N 网安全验证，请稍后重试或在右上角打开原页完成验证。',
      );
    }
    return ModEndorseResult(
      success: false,
      endorsed: !targetEndorse,
      errorCode: 'unknown',
      message: raw.trim().isEmpty ? '同步点赞失败，请检查网络或代理后重试。' : '同步点赞失败：$raw',
    );
  }
}

/// Nexus Mods 星露谷 MOD 核心模型
class NexusMod {
  const NexusMod({
    required this.modId,
    required this.name,
    required this.summary,
    required this.description,
    required this.author,
    required this.version,
    required this.pictureUrl,
    required this.endorsements,
    required this.downloads,
    required this.categoryName,
    required this.updatedAt,
    required this.createdAt,
    this.adultContent = false,
    this.requirements = const [],
    this.tags = const [],
    this.requiringMods = const [],
    this.uid = '',
    this.viewerEndorsed,
  });

  final int modId;
  final String name;
  final String summary;
  final String description;
  final String author;
  final String version;
  final String pictureUrl;
  final int endorsements;
  final int downloads;
  final String categoryName;
  final DateTime? updatedAt;
  final DateTime? createdAt;
  final bool adultContent;
  final List<ModRequirement> requirements;

  /// N 网官方标签列表（含语言标签如 Chinese / English / Japanese / Korean 等）
  final List<String> tags;

  /// 依赖本 MOD 的衍生模组（即 N 网 "Mods requiring this file"，常含社区配套汉化包）
  final List<ModRequirement> requiringMods;

  /// N 网全局唯一 modUid（供 GraphQL v2 点赞 Mutation 使用）
  final String uid;

  /// 当前登录用户是否已点赞该 MOD（若接口有返回）
  final bool? viewerEndorsed;

  /// N 网原页面 URL
  String get nexusPageUrl => 'https://www.nexusmods.com/stardewvalley/mods/$modId';

  /// N 网文件下载页 URL（供免费用户快速进入下载）
  String get nexusFilesPageUrl =>
      'https://www.nexusmods.com/stardewvalley/mods/$modId?tab=files';

  /// 单个具体文件的 N 网手动下载页 URL
  String fileDownloadPageUrl(int fileId) =>
      'https://www.nexusmods.com/stardewvalley/mods/$modId?tab=files&file_id=$fileId';

  factory NexusMod.fromJson(Map<String, dynamic> json) {
    final modCat = json['modCategory'] as Map<String, dynamic>?;
    final reqContainer = json['modRequirements'] as Map<String, dynamic>?;
    final nexusReqs = reqContainer?['nexusRequirements'] as Map<String, dynamic>?;
    final reqNodes = nexusReqs?['nodes'] as List<dynamic>? ?? const [];
    final requiringPage =
        reqContainer?['modsRequiringThisMod'] as Map<String, dynamic>?;
    final requiringNodes =
        requiringPage?['nodes'] as List<dynamic>? ?? const [];
    final rawTags = json['tags'] as List<dynamic>? ?? const [];
    final parsedTags = rawTags
        .map((t) => t is Map ? (t['name'] ?? '').toString().trim() : t.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();

    return NexusMod(
      modId: int.tryParse(json['modId']?.toString() ?? '') ?? 0,
      name: (json['name'] ?? '未命名 MOD').toString(),
      summary: (json['summary'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      author: (json['author'] ?? '未知作者').toString(),
      version: (json['version'] ?? '').toString(),
      pictureUrl: (json['pictureUrl'] ?? json['thumbnailUrl'] ?? '').toString(),
      endorsements: int.tryParse(json['endorsements']?.toString() ?? '') ?? 0,
      downloads: int.tryParse(json['downloads']?.toString() ?? '') ?? 0,
      categoryName: (modCat?['name'] ?? '').toString(),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
      adultContent: json['adultContent'] == true,
      requirements: reqNodes
          .whereType<Map<String, dynamic>>()
          .map(ModRequirement.fromJson)
          .toList(),
      tags: parsedTags,
      requiringMods: requiringNodes
          .whereType<Map<String, dynamic>>()
          .map(ModRequirement.fromJson)
          .toList(),
      uid: (json['uid'] ?? '').toString(),
      viewerEndorsed:
          json['viewerEndorsed'] is bool ? json['viewerEndorsed'] as bool : null,
    );
  }
}

/// 分页查询结果
class ModPageResult {
  const ModPageResult({
    required this.mods,
    required this.totalCount,
  });

  final List<NexusMod> mods;
  final int totalCount;
}

/// 应用全局设置模型
class AppSettings {
  const AppSettings({
    this.isPremiumAccount = false,
    this.nexusApiKey = '',
    this.autoTranslate = true,
    this.useCustomProxy = false,
    this.proxyHost = '127.0.0.1',
    this.proxyPort = '7890',
    this.gameModsDir = '',
    this.darkMode = false,
    this.onlyCompatible16 = false,
    this.showAdultContent = false,
    this.followSystemFont = true,
    this.fontScale = 1.0,
  });

  /// 是否启用 N 网 Premium 会员直链下载模式
  final bool isPremiumAccount;

  /// 用户个人的 Nexus Mods API Key（仅会员直链下载时必填）
  final String nexusApiKey;

  /// 是否自动将英文简介即时翻译为中文
  final bool autoTranslate;

  /// 是否手动指定本地代理（针对非 TUN 全局代理的加速器/代理软件）
  final bool useCustomProxy;
  final String proxyHost;
  final String proxyPort;

  /// 绑定的星露谷游戏 Mods 文件夹路径
  final String gameModsDir;

  /// 深色模式开关
  final bool darkMode;

  /// 浏览列表时是否仅展示 1.6 兼容 MOD
  final bool onlyCompatible16;

  /// 是否已通过 18+ 年龄确认并显示成人限制内容
  final bool showAdultContent;

  /// 是否跟随手机/电脑系统默认字体大小（开启后完全使用系统字体缩放，不强行覆盖）
  final bool followSystemFont;

  /// 关闭「跟随系统默认字体」后的自定义全局字体缩放倍率（0.80 ~ 1.30）
  final double fontScale;

  /// 计算当前应生效的全局 TextScaler
  TextScaler resolveTextScaler(TextScaler systemScaler) {
    if (followSystemFont) return systemScaler;
    return TextScaler.linear(fontScale.clamp(0.80, 1.30).toDouble());
  }

  AppSettings copyWith({
    bool? isPremiumAccount,
    String? nexusApiKey,
    bool? autoTranslate,
    bool? useCustomProxy,
    String? proxyHost,
    String? proxyPort,
    String? gameModsDir,
    bool? darkMode,
    bool? onlyCompatible16,
    bool? showAdultContent,
    bool? followSystemFont,
    double? fontScale,
  }) {
    return AppSettings(
      isPremiumAccount: isPremiumAccount ?? this.isPremiumAccount,
      nexusApiKey: nexusApiKey ?? this.nexusApiKey,
      autoTranslate: autoTranslate ?? this.autoTranslate,
      useCustomProxy: useCustomProxy ?? this.useCustomProxy,
      proxyHost: proxyHost ?? this.proxyHost,
      proxyPort: proxyPort ?? this.proxyPort,
      gameModsDir: gameModsDir ?? this.gameModsDir,
      darkMode: darkMode ?? this.darkMode,
      onlyCompatible16: onlyCompatible16 ?? this.onlyCompatible16,
      showAdultContent: showAdultContent ?? this.showAdultContent,
      followSystemFont: followSystemFont ?? this.followSystemFont,
      fontScale: fontScale ?? this.fontScale,
    );
  }
}

/// 下载任务状态
enum DownloadTaskStatus {
  downloading('正在下载'),
  failed('下载失败'),
  cancelled('已取消');

  const DownloadTaskStatus(this.label);
  final String label;
}

/// 正在进行中的下载任务模型
class ActiveDownloadTask {
  ActiveDownloadTask({
    required this.taskId,
    required this.modId,
    required this.modName,
    required this.fileId,
    required this.fileName,
    required this.saveFileName,
    this.downloadUrl,
    this.cookieHeader,
    this.userAgent,
    this.isPremiumTask = false,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.progress = 0.0,
    this.status = DownloadTaskStatus.downloading,
    this.errorMessage,
  });

  final String taskId;
  final int modId;
  final String modName;
  final int fileId;
  final String fileName;
  final String saveFileName;
  String? downloadUrl;
  String? cookieHeader;
  String? userAgent;
  final bool isPremiumTask;
  int receivedBytes;
  int totalBytes;
  double progress;
  DownloadTaskStatus status;
  String? errorMessage;

  String get formattedProgressSize {
    String fmt(int b) {
      if (b <= 0) return '0 KB';
      if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
      return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
    }

    if (totalBytes <= 0) return fmt(receivedBytes);
    return '${fmt(receivedBytes)} / ${fmt(totalBytes)}';
  }
}

/// 已登录的 Nexus Mods 账号信息
class NexusUserProfile {
  const NexusUserProfile({
    this.isLoggedIn = false,
    this.isWebLoggedIn = false,
    this.userId = 0,
    this.username = '',
    this.avatarUrl = '',
    this.isPremium = false,
  });

  final bool isLoggedIn;
  final bool isWebLoggedIn;
  final int userId;
  final String username;
  final String avatarUrl;
  final bool isPremium;

  bool get isSignedIn => isLoggedIn || isWebLoggedIn;

  /// 用于本地分仓与云端同步的账号唯一存储标识（确保多账号严格隔离、不串数据）
  String get accountStorageKey {
    if (!isSignedIn) return 'guest';
    if (userId > 0) return 'uid_$userId';
    final raw = username.trim().toLowerCase();
    if (raw.isEmpty || raw == 'n网已登录用户') {
      return 'nexus_web_default';
    }
    final safe = raw.replaceAll(RegExp(r'[^a-z0-9_\u4e00-\u9fa5]'), '_');
    return safe.isNotEmpty ? 'u_$safe' : 'nexus_web_default';
  }

  /// 面向界面的友好账号归属展示名
  String get displayAccountLabel {
    if (!isSignedIn) return '游客模式（未登录）';
    if (username.trim().isNotEmpty) return username.trim();
    if (userId > 0) return 'N网账号 #$userId';
    return 'N网已登录账号';
  }

  String get membershipLabel {
    if (!isLoggedIn && !isWebLoggedIn) return '未登录';
    return isPremium ? 'Nexus Premium 会员' : '免费账号';
  }

  Map<String, dynamic> toJson() => {
        'isLoggedIn': isLoggedIn,
        'isWebLoggedIn': isWebLoggedIn,
        'userId': userId,
        'username': username,
        'avatarUrl': avatarUrl,
        'isPremium': isPremium,
      };

  factory NexusUserProfile.fromJson(Map<String, dynamic> json) {
    return NexusUserProfile(
      isLoggedIn: json['isLoggedIn'] == true,
      isWebLoggedIn: json['isWebLoggedIn'] == true,
      userId: int.tryParse(json['userId']?.toString() ?? '') ?? 0,
      username: (json['username'] ?? '').toString(),
      avatarUrl: (json['avatarUrl'] ?? '').toString(),
      isPremium: json['isPremium'] == true,
    );
  }
}

/// WebDAV 云同步配置模型（默认适配国内免费的坚果云 WebDAV，亦兼容 Alist / Nextcloud）
class WebDavSyncConfig {
  const WebDavSyncConfig({
    this.serverUrl = 'https://dav.jianguoyun.com/dav/',
    this.username = '',
    this.password = '',
    this.remoteDir = 'StardewNW',
    this.autoSync = false,
    this.lastSyncedAt,
  });

  final String serverUrl;
  final String username;
  final String password;
  final String remoteDir;
  final bool autoSync;
  final DateTime? lastSyncedAt;

  bool get isConfigured =>
      serverUrl.trim().isNotEmpty &&
      username.trim().isNotEmpty &&
      password.trim().isNotEmpty;

  WebDavSyncConfig copyWith({
    String? serverUrl,
    String? username,
    String? password,
    String? remoteDir,
    bool? autoSync,
    DateTime? lastSyncedAt,
  }) {
    return WebDavSyncConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      remoteDir: remoteDir ?? this.remoteDir,
      autoSync: autoSync ?? this.autoSync,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'serverUrl': serverUrl,
        'username': username,
        'password': password,
        'remoteDir': remoteDir,
        'autoSync': autoSync,
        'lastSyncedAt': lastSyncedAt?.toIso8601String(),
      };

  factory WebDavSyncConfig.fromJson(Map<String, dynamic> json) {
    return WebDavSyncConfig(
      serverUrl: (json['serverUrl'] ?? 'https://dav.jianguoyun.com/dav/')
          .toString(),
      username: (json['username'] ?? '').toString(),
      password: (json['password'] ?? '').toString(),
      remoteDir: (json['remoteDir'] ?? 'StardewNW').toString(),
      autoSync: json['autoSync'] == true,
      lastSyncedAt: DateTime.tryParse(json['lastSyncedAt']?.toString() ?? ''),
    );
  }
}

/// 下载与安装记录项（支持跨设备跟随账号云同步）
class DownloadedModRecord {
  const DownloadedModRecord({
    required this.modId,
    required this.modName,
    required this.fileName,
    required this.localPath,
    required this.downloadedAt,
    required this.installed,
    this.fileId = 0,
  });

  final int modId;
  final int fileId;
  final String modName;
  final String fileName;
  final String localPath;
  final DateTime downloadedAt;
  final bool installed;

  /// 跨设备同步用的记录去重键
  String get syncRecordKey => '${modId}_${fileName.trim().toLowerCase()}';

  Map<String, dynamic> toJson() => {
        'modId': modId,
        'fileId': fileId,
        'modName': modName,
        'fileName': fileName,
        'localPath': localPath,
        'downloadedAt': downloadedAt.toIso8601String(),
        'installed': installed,
      };

  factory DownloadedModRecord.fromJson(Map<String, dynamic> json) {
    return DownloadedModRecord(
      modId: int.tryParse(json['modId']?.toString() ?? '') ?? 0,
      fileId: int.tryParse(json['fileId']?.toString() ?? '') ?? 0,
      modName: (json['modName'] ?? '').toString(),
      fileName: (json['fileName'] ?? '').toString(),
      localPath: (json['localPath'] ?? '').toString(),
      downloadedAt:
          DateTime.tryParse(json['downloadedAt']?.toString() ?? '') ??
              DateTime.now(),
      installed: json['installed'] == true,
    );
  }
}
