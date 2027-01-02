import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/mod_models.dart';
import 'local_mod_patcher_service.dart';

/// N 网在线 MOD 的中文支持状态判定
enum RemoteChineseSupport {
  /// 本体原生自带中文（N 网标有 Chinese 标签、本身是汉化包、或自带中文文件）
  builtInChinese('自带中文'),

  /// 属于纯外观/立绘/贴图/音乐或底层框架，通常无需文字汉化
  noTextNeeded('纯外观/框架'),

  /// N 网未标注中文（仅英文或其他外语），建议在「汉化」中查找配套汉化包
  missingChinese('无内置中文');

  const RemoteChineseSupport(this.label);
  final String label;
}

/// 在线 MOD 的语言与汉化全景分析结果
class RemoteLanguageInfo {
  const RemoteLanguageInfo({
    required this.support,
    required this.supportedLanguagesZh,
    required this.hasChineseTag,
    required this.isTranslationPackItself,
    required this.chineseFiles,
    required this.summaryHint,
  });

  final RemoteChineseSupport support;

  /// 解析出的支持语言中文名列表（如 ['中文', '英语', '日语', '韩语']）
  final List<String> supportedLanguagesZh;
  final bool hasChineseTag;
  final bool isTranslationPackItself;

  /// 该 MOD 自身文件列表里附带的独立中文补丁文件
  final List<ModFile> chineseFiles;
  final String summaryHint;
}

/// 本地已安装 MOD 的真实磁盘汉化体检状态
enum LocalChineseStatus {
  /// 本地目录已包含官方/社区原版 i18n/zh*.json 或 content.json 内嵌中文
  builtInChinese('自带中文'),

  /// 本地目录包含由星露谷NW自动机翻生成的 i18n/zh.json（支持随时一键删除还原）
  machineTranslatedChinese('机翻中文'),

  /// 本地目录虽无中文，但已在同目录安装了启用的配套独立汉化包（如 SVE - Chinese）
  installedTranslationPack('已装汉化'),

  /// 该文件夹本身就是一个独立中文汉化包
  isTranslationPackSelf('汉化包'),

  /// 底层核心框架或纯图片/外观贴图模组（不含游戏对话/文本），无需汉化
  noTranslationNeeded('无需汉化'),

  /// 本地检测到英文 i18n/default.json 或英文文本配置，但没有任何中文翻译文件或配套汉化包
  missingChinese('缺汉化');

  const LocalChineseStatus(this.label);
  final String label;
}

/// 单个本地已安装模组的底层文件语言探测原始特征（由 Windows Dart 或 Android Shizuku 采集）
class LocalModI18nProbe {
  const LocalModI18nProbe({
    this.hasI18nFolder = false,
    this.hasChineseI18n = false,
    this.defaultI18nHasChinese = false,
    this.hasGeneratedZhI18n = false,
    this.i18nDefaultRelPath = '',
    this.manifestRelPath = '',
    this.hasManifestBackup = false,
    this.dependencyUniqueIds = const [],
    this.requiredDependencyUniqueIds = const [],
    this.allUniqueIds = const [],
    this.uniqueIdSubdirs = const {},
    this.updateKeys = const [],
    this.i18nLanguages = const [],
    this.hasContentJson = false,
    this.contentHasChinese = false,
    this.contentHasTextKeys = false,
    this.hasDll = false,
    this.configRelPath = '',
    this.contentJsonRelPath = '',
    this.hasConfigSchema = false,
    this.hasConfigBackup = false,
  });

  final bool hasI18nFolder;
  final bool hasChineseI18n;

  /// `i18n/default.json` 或 `en.json` 内容本身是否已被社区覆盖补丁替换为中文
  final bool defaultI18nHasChinese;

  /// 是否检测到由星露谷NW自动生成的机翻 i18n/zh.json 标记
  final bool hasGeneratedZhI18n;

  /// 相对该 MOD 根目录的 i18n/default.json（或 en.json）路径，用于一键机翻生成 zh.json
  final String i18nDefaultRelPath;

  /// 相对该 MOD 根目录的主 manifest.json 路径，用于游戏内 GMCM 列表名中文化
  final String manifestRelPath;

  /// 是否存在 manifest.json.stardewnw_orig 原版备份（代表列表名已被汉化，支持一键还原）
  final bool hasManifestBackup;

  /// 从 manifest.json 的 Dependencies/ContentPackFor 以及 content.json 的 HasMod 提取的依赖 UniqueID 列表（含可选依赖）
  final List<String> dependencyUniqueIds;

  /// 严格必选前置 UniqueID 列表（仅含 ContentPackFor 与 IsRequired != false 的 Dependencies，用于缺失前置体检防误报）
  final List<String> requiredDependencyUniqueIds;

  /// 该 MOD 顶层及内部子组件全部 manifest.json 的 UniqueID 列表（兼容多子组件大扩展包）
  final List<String> allUniqueIds;

  /// 各子组件 UniqueID（小写）对应的相对顶层 MOD 目录的子文件夹路径（空字符串表示直接在顶层目录）
  final Map<String, String> uniqueIdSubdirs;

  /// 主 manifest.json 中作者声明的完整原始 UpdateKeys（保留 @subkey 与多平台标识，供 SMAPI 官方查更新接口精准使用）
  final List<String> updateKeys;
  final List<String> i18nLanguages;
  final bool hasContentJson;
  final bool contentHasChinese;
  final bool contentHasTextKeys;
  final bool hasDll;

  /// 相对该 MOD 根目录的主 config.json 路径（若已生成）
  final String configRelPath;

  /// 相对该 MOD 根目录的主 content.json 路径（供解析 Content Patcher ConfigSchema）
  final String contentJsonRelPath;

  /// content.json 是否声明了非空的 ConfigSchema（未进游戏也能可视化预设并自动生成 config.json）
  final bool hasConfigSchema;

  /// 是否存在 config.json.stardewnw_orig 原版备份（支持一键恢复修改前配置）
  final bool hasConfigBackup;

  /// 该本地模组是否支持在「模组配置中心」进行可视化参数调节
  bool get isConfigurable => configRelPath.isNotEmpty || hasConfigSchema;

  /// 根据子组件 UniqueID 解析它在当前 MOD 顶层文件夹内的真实相对子目录（用于多子包/嵌套目录精准覆写）
  String subdirForUniqueId(String uniqueId) {
    final key = uniqueId.trim().toLowerCase();
    if (key.isNotEmpty && uniqueIdSubdirs.containsKey(key)) {
      return uniqueIdSubdirs[key] ?? '';
    }
    if (uniqueIdSubdirs.isEmpty && manifestRelPath.contains('/')) {
      final idx = manifestRelPath.lastIndexOf('/');
      return idx > 0 ? manifestRelPath.substring(0, idx) : '';
    }
    return '';
  }

  factory LocalModI18nProbe.fromMap(Map<String, dynamic> m) {
    final langsRaw = m['i18nLanguages'] as List<dynamic>? ?? const [];
    final depsRaw = m['dependencyUniqueIds'] as List<dynamic>? ?? const [];
    final reqDepsRaw =
        m['requiredDependencyUniqueIds'] as List<dynamic>? ?? const [];
    final allUidsRaw = m['allUniqueIds'] as List<dynamic>? ?? const [];
    final updateKeysRaw = m['updateKeys'] as List<dynamic>? ?? const [];
    final subdirsRaw = m['uniqueIdSubdirs'];
    final subdirsMap = <String, String>{};
    if (subdirsRaw is Map) {
      subdirsRaw.forEach((k, v) {
        final key = k.toString().trim().toLowerCase();
        if (key.isNotEmpty) {
          subdirsMap[key] = v.toString().replaceAll('\\', '/').trim();
        }
      });
    }
    return LocalModI18nProbe(
      hasI18nFolder: m['hasI18nFolder'] == true,
      hasChineseI18n: m['hasChineseI18n'] == true,
      defaultI18nHasChinese: m['defaultI18nHasChinese'] == true,
      hasGeneratedZhI18n: m['hasGeneratedZhI18n'] == true,
      i18nDefaultRelPath: (m['i18nDefaultRelPath'] ?? '').toString(),
      manifestRelPath: (m['manifestRelPath'] ?? '').toString(),
      hasManifestBackup: m['hasManifestBackup'] == true,
      dependencyUniqueIds: depsRaw.map((e) => e.toString()).toList(),
      requiredDependencyUniqueIds:
          reqDepsRaw.map((e) => e.toString()).toList(),
      allUniqueIds: allUidsRaw.map((e) => e.toString()).toList(),
      uniqueIdSubdirs: subdirsMap,
      updateKeys: updateKeysRaw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      i18nLanguages: langsRaw.map((e) => e.toString()).toList(),
      hasContentJson: m['hasContentJson'] == true,
      contentHasChinese: m['contentHasChinese'] == true,
      contentHasTextKeys: m['contentHasTextKeys'] == true,
      hasDll: m['hasDll'] == true,
      configRelPath: (m['configRelPath'] ?? '').toString(),
      contentJsonRelPath: (m['contentJsonRelPath'] ?? '').toString(),
      hasConfigSchema: m['hasConfigSchema'] == true,
      hasConfigBackup: m['hasConfigBackup'] == true,
    );
  }
}

/// 本地已安装模组的最终汉化体检结果
class LocalModAuditResult {
  const LocalModAuditResult({
    required this.status,
    required this.detailHint,
    required this.detectedLanguagesZh,
    this.matchedTranslationPackName,
  });

  final LocalChineseStatus status;
  final String detailHint;
  final List<String> detectedLanguagesZh;
  final String? matchedTranslationPackName;
}

/// 星露谷全链路 MOD 语言识别与汉化体检服务
class ModLocalizationService {
  /// N 网官方语言 Tag -> 中文名映射
  static const Map<String, String> _nexusLangTagToZh = {
    'chinese': '中文',
    'english': '英语',
    'japanese': '日语',
    'korean': '韩语',
    'russian': '俄语',
    'spanish': '西班牙语',
    'french': '法语',
    'german': '德语',
    'portuguese': '葡萄牙语',
    'italian': '意大利语',
    'polish': '波兰语',
    'turkish': '土耳其语',
    'ukrainian': '乌克兰语',
    'hungarian': '匈牙利语',
    'thai': '泰语',
    'vietnamese': '越南语',
    'dutch': '荷兰语',
    'czech': '捷克语',
    'other languages': '其他多语言',
  };

  /// i18n JSON 语言文件名 -> 中文名映射（如 zh.json -> 中文）
  static const Map<String, String> _i18nCodeToZh = {
    'zh': '中文',
    'zh-cn': '简体中文',
    'zh_cn': '简体中文',
    'zh-tw': '繁体中文',
    'zh_tw': '繁体中文',
    'zh-hk': '繁体中文',
    'en': '英语',
    'default': '英语(默认)',
    'ja': '日语',
    'ko': '韩语',
    'ru': '俄语',
    'es': '西班牙语',
    'fr': '法语',
    'de': '德语',
    'pt': '葡萄牙语',
    'pt-br': '葡萄牙语',
    'it': '意大利语',
    'pl': '波兰语',
    'tr': '土耳其语',
    'hu': '匈牙利语',
    'uk': '乌克兰语',
    'th': '泰语',
    'vi': '越南语',
  };

  /// 纯底层框架/工具（本身几乎无剧情或仅为技术依赖，不误报「缺汉化」）
  static const Set<int> _pureFrameworkNexusIds = {
    1915, // Content Patcher
    2400, // SMAPI
    1348, // SpaceCore
    1720, // Json Assets
    3231, // Farm Type Manager
    2364, // Expanded Preconditions Utility
    5411, // Mail Framework Mod
    10192, // Fashion Sense
    9969, // Alternative Textures
    1333, // Console Commands / Save Backup 等内置框架
  };

  static const Set<String> _pureFrameworkNames = {
    'content patcher',
    'spacecore',
    'farm type manager',
    'json assets',
    'expanded preconditions utility',
    'mail framework mod',
    'console commands',
    'save backup',
    'error handler',
    'custom companions',
    'extra map layers',
    'shop tile framework',
    'producer framework mod',
    'daisy niko tilesheets',
    'custom npc exclusions',
  };

  /// 纯视觉/音频类 N 网分类（若没有标注文字，通常不需要中文汉化）
  static const Set<String> _visualOnlyCategories = {
    'portraits',
    'visuals and graphics',
    'buildings',
    'audio',
    'clothing',
    'player',
    'pets / horses',
    'interiors',
  };

  static final RegExp _zhNameMarkerReg = RegExp(
    r'(chinese|中文|汉化|漢化|简体|繁体|繁體|\bchs\b|\bcht\b|\bzh[-_]?cn\b|\bzh[-_]?tw\b|\bcn\s*trans|\(cn\)|\[cn\]|-\s*cn\b)',
    caseSensitive: false,
  );

  static final RegExp _zhDescIncludedReg = RegExp(
    r'(simplified\s+chinese|traditional\s+chinese|chinese\s+translation\s+included|'
    r'supports?\s+chinese|available\s+in\s+.*chinese|内置中文|自带中文|支持中文|已含简体中文|包含中文)',
    caseSensitive: false,
  );

  /// 1. 分析在线 N 网 MOD 的多语言支持情况与中文汉化状态
  static RemoteLanguageInfo analyzeRemoteMod(
    NexusMod mod, {
    List<ModFile> files = const [],
  }) {
    final langs = <String>[];
    bool hasChineseTag = false;

    for (final rawTag in mod.tags) {
      final lower = rawTag.trim().toLowerCase();
      final zh = _nexusLangTagToZh[lower];
      if (zh != null) {
        if (lower == 'chinese') hasChineseTag = true;
        if (!langs.contains(zh)) langs.add(zh);
      }
    }
    // 把中文、英语排在最前面便于阅读
    langs.sort((a, b) {
      int rank(String s) {
        if (s == '中文') return 0;
        if (s == '英语') return 1;
        if (s == '其他多语言') return 99;
        return 10;
      }

      return rank(a).compareTo(rank(b));
    });

    final isPackItself = _zhNameMarkerReg.hasMatch(mod.name) ||
        mod.categoryName.toLowerCase() == 'translation';

    // 检查可下载文件列表里是否直接附带独立的中文语言文件
    final chineseFiles = files
        .where(
          (f) =>
              f.category.toUpperCase() != 'OLD_VERSION' &&
              (_zhNameMarkerReg.hasMatch(f.name) ||
                  _zhNameMarkerReg.hasMatch(f.description)),
        )
        .toList();

    final descMentionsZh =
        _zhDescIncludedReg.hasMatch('${mod.summary}\n${mod.description}');

    if (isPackItself) {
      if (!langs.contains('中文')) langs.insert(0, '中文');
      return RemoteLanguageInfo(
        support: RemoteChineseSupport.builtInChinese,
        supportedLanguagesZh: langs,
        hasChineseTag: true,
        isTranslationPackItself: true,
        chineseFiles: chineseFiles,
        summaryHint: '该 MOD 本身就是中文汉化/翻译包，配合原版前置安装即可生效。',
      );
    }

    if (hasChineseTag || chineseFiles.isNotEmpty || descMentionsZh) {
      if (!langs.contains('中文')) langs.insert(0, '中文');
      final reason = chineseFiles.isNotEmpty
          ? '本 MOD 的「文件」页直接附带了中文汉化补丁文件，记得一起下载安装！'
          : (hasChineseTag
              ? 'N 网官方语言标签已标注支持中文（通常内置 i18n/zh.json，安装即自动显示中文）。'
              : '作者简介中已注明支持或内置中文语言。');
      return RemoteLanguageInfo(
        support: RemoteChineseSupport.builtInChinese,
        supportedLanguagesZh: langs,
        hasChineseTag: hasChineseTag,
        isTranslationPackItself: false,
        chineseFiles: chineseFiles,
        summaryHint: reason,
      );
    }

    final catLower = mod.categoryName.trim().toLowerCase();
    final isPureVisualOrFramework =
        _pureFrameworkNexusIds.contains(mod.modId) ||
            _visualOnlyCategories.contains(catLower);
    if (isPureVisualOrFramework) {
      return RemoteLanguageInfo(
        support: RemoteChineseSupport.noTextNeeded,
        supportedLanguagesZh: langs,
        hasChineseTag: false,
        isTranslationPackItself: false,
        chineseFiles: const [],
        summaryHint: '属于外观美化/音效或底层前置框架，通常不含游戏内英文对话，无需额外汉化。',
      );
    }

    return RemoteLanguageInfo(
      support: RemoteChineseSupport.missingChinese,
      supportedLanguagesZh: langs,
      hasChineseTag: false,
      isTranslationPackItself: false,
      chineseFiles: const [],
      summaryHint:
          'N 网未标注内置中文，直接安装游戏内大概率显示英文；点击下方「汉化」可一键检索社区配套中文汉化包！',
    );
  }

  /// 2. 扫描单个本地文件夹（Windows/普通目录端）的 i18n、manifest 与 content.json 特征
  static Future<LocalModI18nProbe> probeLocalDirectory(Directory modDir) async {
    bool hasI18n = false;
    bool hasZhI18n = false;
    bool defaultI18nHasZh = false;
    bool hasGeneratedZhI18n = false;
    String i18nDefaultRelPath = '';
    String manifestRelPath = '';
    bool hasManifestBackup = false;
    final depUids = <String>[];
    final depSeenLower = <String>{};
    final reqDepUids = <String>[];
    final reqDepSeenLower = <String>{};
    final allUids = <String>[];
    final uidSeenLower = <String>{};
    final uniqueIdSubdirs = <String, String>{};
    final updateKeys = <String>[];
    final updateKeySeen = <String>{};
    final i18nLangs = <String>{};
    bool hasContentJson = false;
    bool contentHasZh = false;
    bool contentHasTextKeys = false;
    bool hasDll = false;
    String configRelPath = '';
    String contentJsonRelPath = '';
    bool hasConfigSchema = false;
    bool hasConfigBackup = false;
    int extraJsonChecked = 0;

    void addDepUid(String raw, {bool required = false}) {
      for (final part in raw.split(',')) {
        final u = part.trim();
        if (u.isNotEmpty && !u.contains(' ') && u.contains('.')) {
          final lower = u.toLowerCase();
          if (depSeenLower.add(lower)) {
            depUids.add(u);
          }
          if (required && reqDepSeenLower.add(lower)) {
            reqDepUids.add(u);
          }
        }
      }
    }

    void addSelfUid(String raw, {String subdirRel = ''}) {
      final u = raw.trim();
      if (u.isEmpty) return;
      final lower = u.toLowerCase();
      if (uidSeenLower.add(lower)) {
        allUids.add(u);
      }
      uniqueIdSubdirs.putIfAbsent(lower, () => subdirRel);
    }

    String relOf(String fullPath) =>
        p.relative(fullPath, from: modDir.path).replaceAll('\\', '/');

    /// 首尾双头抽样读取文件文本：防止大文件前半段全是 ConfigSchema 英文定义导致漏判后半段中文
    Future<String> readHeadAndTailText(File file, int chunkBytes) async {
      try {
        final raf = await file.open();
        try {
          final len = await raf.length();
          if (len <= 0) return '';
          final headBytes = await raf.read(chunkBytes);
          final head = utf8.decode(headBytes, allowMalformed: true);
          if (len <= chunkBytes) return head;
          final tailOffset = len > chunkBytes * 2 ? len - chunkBytes : chunkBytes;
          await raf.setPosition(tailOffset);
          final tailBytes = await raf.read(chunkBytes);
          final tail = utf8.decode(tailBytes, allowMalformed: true);
          return '$head\n$tail';
        } finally {
          await raf.close();
        }
      } catch (_) {
        return '';
      }
    }

    Future<bool> sampleContainsChinese(
      File file, {
      int chunkBytes = 32768,
      int minChars = 4,
    }) async {
      final sample = await readHeadAndTailText(file, chunkBytes);
      if (sample.isEmpty) return false;
      final cnCount =
          RegExp(r'[\u4e00-\u9fa5]').allMatches(sample).take(minChars).length;
      return cnCount >= minChars ||
          RegExp(r'"Language"\s*:\s*"zh"', caseSensitive: false)
              .hasMatch(sample);
    }

    final hasModReg = RegExp(
      r'"HasMod"\s*:\s*"([^"]+)"',
      caseSensitive: false,
    );

    Future<void> walk(Directory dir, int depth) async {
      if (depth > 5) return;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          final name = p.basename(entity.path);
          final lower = name.toLowerCase();
          if (entity is Directory) {
            if (lower == 'i18n') {
              hasI18n = true;
              await for (final f in entity.list(followLinks: false)) {
                if (f is File) {
                  final fLower = p.basename(f.path).toLowerCase();
                  if (fLower == '.stardewnw_zh_gen') {
                    hasGeneratedZhI18n = true;
                  } else if (fLower.endsWith('.json')) {
                    final code =
                        p.basenameWithoutExtension(f.path).toLowerCase();
                    i18nLangs.add(code);
                    if (isChineseI18nCode(code)) {
                      hasZhI18n = true;
                    }
                    if (code == 'default' ||
                        code == 'en' ||
                        code == 'en-us' ||
                        code == 'en_us' ||
                        code == 'en-gb' ||
                        code == 'english') {
                      if (code == 'default' || i18nDefaultRelPath.isEmpty) {
                        i18nDefaultRelPath = relOf(f.path);
                      }
                      if (!defaultI18nHasZh &&
                          await sampleContainsChinese(
                            f,
                            chunkBytes: 32768,
                            minChars: 4,
                          )) {
                        defaultI18nHasZh = true;
                      }
                    }
                  }
                }
              }
            } else if (depth < 4 && !lower.startsWith('.')) {
              await walk(entity, depth + 1);
            }
          } else if (entity is File) {
            if (lower == 'manifest.json' && depth <= 4) {
              if (manifestRelPath.isEmpty && depth <= 1) {
                manifestRelPath = relOf(entity.path);
                if (await File('${entity.path}.stardewnw_orig').exists()) {
                  hasManifestBackup = true;
                }
              }
              try {
                final mObj = LocalModPatcherService.parseJsoncObject(
                  await entity.readAsString(),
                );
                if (mObj != null) {
                  dynamic readCi(Map<String, dynamic> m, String key) {
                    if (m.containsKey(key)) return m[key];
                    final kl = key.toLowerCase();
                    for (final e in m.entries) {
                      if (e.key.toLowerCase() == kl) return e.value;
                    }
                    return null;
                  }

                  final uid = (readCi(mObj, 'UniqueID') ?? '').toString();
                  final manifestRel = relOf(entity.path);
                  final slashIdx = manifestRel.lastIndexOf('/');
                  final subdirRel =
                      slashIdx > 0 ? manifestRel.substring(0, slashIdx) : '';
                  addSelfUid(uid, subdirRel: subdirRel);
                  if (depth <= 1 && updateKeys.isEmpty) {
                    final rawKeys = readCi(mObj, 'UpdateKeys');
                    if (rawKeys is List) {
                      for (final k in rawKeys) {
                        final s = k.toString().trim();
                        if (s.isNotEmpty && updateKeySeen.add(s.toLowerCase())) {
                          updateKeys.add(s);
                        }
                      }
                    }
                  }
                  final cpf = readCi(mObj, 'ContentPackFor');
                  if (cpf is Map) {
                    final cpfMap = Map<String, dynamic>.from(cpf);
                    addDepUid(
                      (readCi(cpfMap, 'UniqueID') ?? '').toString(),
                      required: true,
                    );
                  }
                  final deps = readCi(mObj, 'Dependencies');
                  if (deps is List) {
                    for (final d in deps) {
                      if (d is Map) {
                        final dMap = Map<String, dynamic>.from(d);
                        final rawReq = readCi(dMap, 'IsRequired');
                        final isReq = rawReq == null
                            ? true
                            : (rawReq is bool
                                ? rawReq
                                : rawReq.toString().trim().toLowerCase() !=
                                    'false');
                        addDepUid(
                          (readCi(dMap, 'UniqueID') ?? '').toString(),
                          required: isReq,
                        );
                      }
                    }
                  }
                }
              } catch (_) {}
            } else if (lower.endsWith('.dll')) {
              hasDll = true;
            } else if (lower == 'config.json' && depth <= 2) {
              if (configRelPath.isEmpty || depth == 0) {
                configRelPath = relOf(entity.path);
                if (await File('${entity.path}.stardewnw_orig').exists()) {
                  hasConfigBackup = true;
                }
              }
            } else if (lower == 'content.json') {
              hasContentJson = true;
              if (depth <= 2 && (contentJsonRelPath.isEmpty || depth == 0)) {
                contentJsonRelPath = relOf(entity.path);
              }
              final sample = await readHeadAndTailText(entity, 65536);
              if (sample.isNotEmpty) {
                final analysis = analyzeContentJsonText(sample);
                if (analysis.hasChinese) contentHasZh = true;
                if (analysis.hasTextKeys) contentHasTextKeys = true;
                if (!hasConfigSchema &&
                    depth <= 2 &&
                    RegExp(
                      r'"ConfigSchema"\s*:\s*\{[^}]*"',
                      caseSensitive: false,
                    ).hasMatch(sample)) {
                  hasConfigSchema = true;
                }
                // 提取独立汉化包在 content.json 里通过 "HasMod" 指向的原 MOD UniqueID
                for (final m in hasModReg.allMatches(sample)) {
                  addDepUid(m.group(1) ?? '');
                }
              }
            } else if (lower.endsWith('.json') &&
                lower != 'manifest.json' &&
                lower != 'config.json' &&
                !contentHasZh &&
                extraJsonChecked < 32) {
              extraJsonChecked++;
              if (await sampleContainsChinese(
                entity,
                chunkBytes: 16384,
                minChars: 4,
              )) {
                contentHasZh = true;
              }
            }
          }
        }
      } catch (_) {}
    }

    await walk(modDir, 0);
    return LocalModI18nProbe(
      hasI18nFolder: hasI18n,
      hasChineseI18n: hasZhI18n,
      defaultI18nHasChinese: defaultI18nHasZh,
      hasGeneratedZhI18n: hasGeneratedZhI18n,
      i18nDefaultRelPath: i18nDefaultRelPath,
      manifestRelPath: manifestRelPath,
      hasManifestBackup: hasManifestBackup,
      dependencyUniqueIds: depUids,
      requiredDependencyUniqueIds: reqDepUids,
      allUniqueIds: allUids,
      uniqueIdSubdirs: uniqueIdSubdirs,
      updateKeys: updateKeys,
      i18nLanguages: i18nLangs.toList(),
      hasContentJson: hasContentJson,
      contentHasChinese: contentHasZh,
      contentHasTextKeys: contentHasTextKeys,
      hasDll: hasDll,
      configRelPath: configRelPath,
      contentJsonRelPath: contentJsonRelPath,
      hasConfigSchema: hasConfigSchema,
      hasConfigBackup: hasConfigBackup,
    );
  }

  /// 对 content.json 样本判断：是否内嵌中文 / 是否包含需要汉化的文本数据目标
  static ({bool hasChinese, bool hasTextKeys}) analyzeContentJsonText(
    String sample,
  ) {
    final cnCount = RegExp(r'[\u4e00-\u9fa5]').allMatches(sample).length;
    final hasZhLangCond = RegExp(
      r'"Language"\s*:\s*"zh"',
      caseSensitive: false,
    ).hasMatch(sample);
    final hasChinese = cnCount >= 4 || hasZhLangCond;

    final hasTextKeys = RegExp(
      r'(Characters/Dialogue|Data/Events|Strings/|Data/mail|Data/Quests|'
      r'Data/ObjectInformation|Data/Objects|Data/Festivals|Data/EngagementDialogue|'
      r'"DisplayName"|"Description"|"Name"\s*:\s*"[^"]+"\s*,\s*"Description")',
      caseSensitive: false,
    ).hasMatch(sample);
    return (hasChinese: hasChinese, hasTextKeys: hasTextKeys);
  }

  /// 3. 对整份本地已安装 MOD 列表做全量汉化体检（包含覆盖式中文检测 + UniqueID/HasMod 依赖链路 + 中文名辅助识别独立汉化包）
  static Map<String, LocalModAuditResult> auditInstalledMods(
    List<
        ({
          String key,
          String name,
          String folderName,
          int nexusId,
          bool enabled,
          LocalModI18nProbe probe,
          String uniqueId,
        })> mods, {
    Map<String, String> zhNamesByKey = const {},
  }) {
    // 第一轮：找出全部启用态的「独立中文汉化包」，建立其依赖的 UniqueID 与目标核心关键词索引
    // 严防误判：普通自带中文的 Content Patcher 美化/扩展模组只依赖框架，绝不能当成独立汉化包去碰瓷同系列兄弟模组！
    const genericFrameworkUids = {
      'pathoschild.contentpatcher',
      'spacechase0.spacecore',
      'spacechase0.genericmodconfigmenu',
      'esca.farmtypemanager',
      'peacefulend.alternativetextures',
      'peacefulend.fashionsense',
      'spacechase0.jsonassets',
      'digus.mailframeworkmod',
      'cherry.shoptileframework',
      'peacefulend.customcompanions',
      'cherry.expandedpreconditionsutility',
      'esca.customnpcexclusions',
      'aedenthorn.extramaplayers',
      'sophie.calcifer',
      'selph.extramachineconfig',
      'digus.producerframeworkmod',
      'spacechase0.dynamicgameassets',
      'platonymous.toolkit',
      'platonymous.tmxloader',
    };

    final translationPacks = <({
      String key,
      String name,
      String cleanTarget,
      Set<String> tokens,
      Set<String> depUniqueIdsLower,
      bool isExplicitPack,
    })>[];

    bool isSelfPack(String name, String folder) {
      return _zhNameMarkerReg.hasMatch(name) ||
          _zhNameMarkerReg.hasMatch(folder);
    }

    for (final m in mods) {
      if (!m.enabled) continue;
      final packByName = isSelfPack(m.name, m.folderName);
      final nonFrameworkDeps = m.probe.dependencyUniqueIds
          .map((u) => u.trim().toLowerCase())
          .where((u) => u.isNotEmpty && !genericFrameworkUids.contains(u))
          .toSet();
      final packByZhContentAndDep = !packByName &&
          (m.probe.hasChineseI18n ||
              m.probe.defaultI18nHasChinese ||
              m.probe.contentHasChinese) &&
          nonFrameworkDeps.isNotEmpty;
      if (packByName || packByZhContentAndDep) {
        final target = _stripTranslationPackLabel('${m.name} ${m.folderName}');
        translationPacks.add((
          key: m.key,
          name: m.name,
          cleanTarget: target,
          tokens: _extractMeaningfulTokens(target),
          depUniqueIdsLower: nonFrameworkDeps,
          isExplicitPack: packByName,
        ));
      }
    }

    final results = <String, LocalModAuditResult>{};

    for (final m in mods) {
      final langsZh = mapI18nCodesToZh(m.probe.i18nLanguages);

      // 情况 1：该模组本身就是一个中文汉化包
      if (isSelfPack(m.name, m.folderName)) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.isTranslationPackSelf,
          detailHint: '独立中文汉化补丁包',
          detectedLanguagesZh: langsZh.isEmpty ? const ['中文'] : langsZh,
        );
        continue;
      }

      // 情况 2：目录内实锤检测到 i18n/zh*.json 或 i18n/default.json 已被覆盖汉化为中文
      if (m.probe.hasChineseI18n) {
        if (m.probe.hasGeneratedZhI18n) {
          results[m.key] = LocalModAuditResult(
            status: LocalChineseStatus.machineTranslatedChinese,
            detailHint: '已由星露谷NW自动生成 i18n/zh.json（可随时一键删除或换装人工精翻）',
            detectedLanguagesZh: langsZh,
          );
        } else {
          results[m.key] = LocalModAuditResult(
            status: LocalChineseStatus.builtInChinese,
            detailHint: langsZh.isNotEmpty
                ? '已含中文 i18n/zh.json（共 ${langsZh.length} 种语言：${langsZh.take(4).join('、')}${langsZh.length > 4 ? '等' : ''}）'
                : '已检测到本地 i18n/zh.json 中文语言包',
            detectedLanguagesZh: langsZh,
          );
        }
        continue;
      }

      if (m.probe.defaultI18nHasChinese) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.builtInChinese,
          detailHint: '已检测到 i18n/default.json 已覆盖为中文（汉化已生效）',
          detectedLanguagesZh: [...langsZh, if (!langsZh.contains('中文')) '中文'],
        );
        continue;
      }

      // 情况 3：跨模组交叉匹配 —— 玩家是否已经单独安装了配套独立汉化包（优先 UniqueID / HasMod 依赖精准匹配）
      final candidateUids = <String>{
        if (m.uniqueId.trim().isNotEmpty) m.uniqueId.trim().toLowerCase(),
        ...m.probe.allUniqueIds
            .map((u) => u.trim().toLowerCase())
            .where((u) => u.isNotEmpty),
      };
      final matchedPack = _findMatchingInstalledTranslationPack(
        modKey: m.key,
        modName: m.name,
        folderName: m.folderName,
        zhModName: zhNamesByKey[m.key] ?? '',
        modUniqueIdsLower: candidateUids,
        packs: translationPacks,
      );
      if (matchedPack != null) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.installedTranslationPack,
          detailHint: '已安装配套汉化包：$matchedPack',
          detectedLanguagesZh: [...langsZh, if (!langsZh.contains('中文')) '中文'],
          matchedTranslationPackName: matchedPack,
        );
        continue;
      }

      // 情况 4：content.json 或子数据 JSON 内已直接包含中文文本
      if (m.probe.contentHasChinese) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.builtInChinese,
          detailHint: '已检测到内容包/数据文件内嵌中文文本（汉化已生效）',
          detectedLanguagesZh: [...langsZh, if (!langsZh.contains('中文')) '中文'],
        );
        continue;
      }

      // 情况 5：已知纯底层框架（无需汉化）
      final lowerName = m.name.toLowerCase();
      if (_pureFrameworkNexusIds.contains(m.nexusId) ||
          _pureFrameworkNames.any((fw) => lowerName == fw || lowerName.startsWith('$fw '))) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.noTranslationNeeded,
          detailHint: '底层前置/工具框架，无需额外汉化',
          detectedLanguagesZh: langsZh,
        );
        continue;
      }

      // 情况 6：存在 i18n 目录（说明这个 MOD 有外语可翻译界面/对话）但没有任何 zh*.json -> 100% 实锤缺汉化！
      if (m.probe.hasI18nFolder) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.missingChinese,
          detailHint: langsZh.isNotEmpty
              ? '检测到本地语言文件（${langsZh.take(3).join('、')}），但缺少中文 zh.json'
              : '存在 i18n 文本目录但未检测到中文语言包',
          detectedLanguagesZh: langsZh,
        );
        continue;
      }

      // 情况 7：Content Patcher 内容包包含对话/事件/物品/任务英文文本，但无中文也无配套汉化包 -> 缺汉化！
      if (m.probe.hasContentJson && m.probe.contentHasTextKeys) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.missingChinese,
          detailHint: '英文文本直接写在 content.json 中（无标准 i18n 文件，无法安全机翻，请点「找汉化」）',
          detectedLanguagesZh: langsZh,
        );
        continue;
      }

      // 情况 8：纯图片/贴图/肖像/音效内容包（无 i18n 且 content.json 无文本键）-> 无需汉化
      if (m.probe.hasContentJson && !m.probe.contentHasTextKeys && !m.probe.hasDll) {
        results[m.key] = LocalModAuditResult(
          status: LocalChineseStatus.noTranslationNeeded,
          detailHint: '纯外观/贴图/肖像类资源包，通常无需汉化',
          detectedLanguagesZh: langsZh,
        );
        continue;
      }

      // 情况 9：无 i18n、无文本的普通小功能插件或未知结构 -> 标记无需汉化避免过度误报
      results[m.key] = LocalModAuditResult(
        status: LocalChineseStatus.noTranslationNeeded,
        detailHint: m.probe.hasDll
            ? '未发现独立 i18n 语言文件（可能无需汉化或硬编码英文）'
            : '未检测到可翻译的文本目录',
        detectedLanguagesZh: langsZh,
      );
    }

    return results;
  }

  static bool isChineseI18nCode(String code) {
    final c = code.trim().toLowerCase();
    return c == 'zh' ||
        c == 'zh-cn' ||
        c == 'zh_cn' ||
        c == 'zh-tw' ||
        c == 'zh_tw' ||
        c == 'zh-hk' ||
        c == 'zh_hk' ||
        c == 'zh-hans' ||
        c == 'zh_hans' ||
        c == 'zh-hant' ||
        c == 'zh_hant' ||
        c == 'cn' ||
        c == 'chs' ||
        c == 'cht' ||
        c == 'chinese';
  }

  static List<String> mapI18nCodesToZh(List<String> codes) {
    final out = <String>[];
    for (final raw in codes) {
      final c = raw.trim().toLowerCase();
      final mapped = _i18nCodeToZh[c];
      if (mapped != null && !out.contains(mapped)) {
        out.add(mapped);
      }
    }
    return out;
  }

  static String? _findMatchingInstalledTranslationPack({
    required String modKey,
    required String modName,
    required String folderName,
    required String zhModName,
    required Set<String> modUniqueIdsLower,
    required List<
        ({
          String key,
          String name,
          String cleanTarget,
          Set<String> tokens,
          Set<String> depUniqueIdsLower,
          bool isExplicitPack,
        })> packs,
  }) {
    if (packs.isEmpty) return null;

    // 1. 最高置信度：独立汉化包在 manifest.json 的 Dependencies/ContentPackFor 或 content.json 的 HasMod 中显式引用了当前 MOD 的任意 UniqueID
    if (modUniqueIdsLower.isNotEmpty) {
      for (final pack in packs) {
        if (pack.key == modKey) continue;
        for (final uid in modUniqueIdsLower) {
          if (pack.depUniqueIdsLower.contains(uid)) {
            return pack.name;
          }
        }
      }
    }

    final cleanMod = _stripTranslationPackLabel(modName);
    final cleanZh = _stripTranslationPackLabel(zhModName);
    final modTokens = _extractMeaningfulTokens('$modName $folderName $zhModName');
    if (modTokens.isEmpty && cleanMod.isEmpty && cleanZh.isEmpty) return null;

    for (final pack in packs) {
      if (pack.key == modKey) continue;
      // 严防误匹配：只有名称里显式含 Chinese/中文/汉化 标记的真正独立汉化包，才允许走名称/词重合匹配；
      // 普通带中文的兄弟 MOD 绝不可靠词重合误认成别的 MOD 的配套汉化包！
      if (!pack.isExplicitPack) continue;

      if (cleanMod.length >= 5 &&
          pack.cleanTarget.length >= 5 &&
          (pack.cleanTarget.contains(cleanMod) ||
              cleanMod.contains(pack.cleanTarget))) {
        return pack.name;
      }
      // 中文译名与纯中文独立汉化包交叉匹配（如原 MOD 译名「东悬崖」vs 汉化包「东悬崖简体中文汉化」）
      if (cleanZh.length >= 3 &&
          pack.cleanTarget.length >= 3 &&
          (pack.cleanTarget.contains(cleanZh) ||
              cleanZh.contains(pack.cleanTarget))) {
        return pack.name;
      }
      // 至少命中 2 个有效核心词（或单个长唯一词如 Ridgeside / EastScarp）即确认配套
      int overlap = 0;
      bool hasLongUniqueMatch = false;
      for (final t in modTokens) {
        if (pack.tokens.contains(t)) {
          overlap++;
          if (t.length >= 7) hasLongUniqueMatch = true;
        }
      }
      if (overlap >= 2 || (modTokens.length == 1 && hasLongUniqueMatch)) {
        return pack.name;
      }
    }
    return null;
  }

  static String _stripTranslationPackLabel(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(
          RegExp(
            r'\b(chinese|simplified|traditional|translation|translations|translated|'
            r'chs|cht|zh|cn|pack|patch|for|of|the|mod|mods|cp|smapi)\b',
          ),
          ' ',
        )
        .replaceAll(RegExp(r'(中文|汉化|漢化|简体|繁体|繁體|翻译|補丁|补丁)'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static Set<String> _extractMeaningfulTokens(String raw) {
    const stop = {
      'stardew', 'valley', 'mod', 'mods', 'the', 'and', 'for', 'with',
      'content', 'patcher', 'custom', 'better', 'more', 'new', 'old',
      'chinese', 'translation', 'simplified', 'traditional', 'chs', 'cht',
      'zh', 'cn', 'cp', 'at', 'fs', 'ja', 'smapi', 'pack', 'patch', 'image',
    };
    return _stripTranslationPackLabel(raw)
        .split(' ')
        .where((t) => t.length >= 3 && !stop.contains(t))
        .toSet();
  }
}
