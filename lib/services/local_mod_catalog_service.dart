import 'dart:math' as math;
import '../models/mod_models.dart';

/// 供本地模组回源匹配与智能分类使用的轻量元数据快照
class LocalModMeta {
  const LocalModMeta({
    required this.folderName,
    required this.name,
    required this.author,
    required this.description,
    required this.uniqueId,
    required this.nexusId,
    this.hasDll = false,
    this.dependencyUniqueIds = const [],
  });

  final String folderName;
  final String name;
  final String author;
  final String description;
  final String uniqueId;
  final int nexusId;
  final bool hasDll;
  final List<String> dependencyUniqueIds;
}

/// 本地模组「原 MOD 精准回源匹配」与「大厅同款 8 大类归类」核心算法服务
class LocalModCatalogService {
  static final RegExp _zhCharReg = RegExp(r'[\u4e00-\u9fa5]');
  static final RegExp _latinLetterReg = RegExp(r'[A-Za-z]');

  /// N 网英文原始分类名（小写）到 MOD 广场 7 大类 ID 的精确映射表
  static final Map<String, String> _rawCategoryToGroupId = () {
    final map = <String, String>{};
    for (final g in ModCategoryGroup.allGroups) {
      for (final raw in g.nexusCategories) {
        map[raw.toLowerCase()] = g.id;
      }
    }
    map['translation'] = 'misc';
    map['translations'] = 'misc';
    return map;
  }();

  static const Set<String> _stopWords = {
    'the',
    'and',
    'for',
    'with',
    'from',
    'into',
    'that',
    'this',
    'your',
    'mod',
    'mods',
    'stardew',
    'valley',
    'sdv',
    'smapi',
    'cp',
    'at',
    'ja',
    'ftm',
    'fs',
    'mfm',
    'pfm',
    'stf',
    'dga',
    'tmxl',
    'content',
    'patcher',
    'pack',
    'of',
    'to',
    'in',
    'a',
    'an',
  };

  /// 常见子模块后缀正则（多组件大包解压拆出的子目录常带此类后缀，但 N 网主标题不含）
  static final RegExp _submoduleTailReg = RegExp(
    r'(?:\s*[-–—:|/]+\s*|\s+)'
    r'(?:'
    r'portraits?|visuals?|sprites?|textures?|retextures?|recolors?|'
    r'addons?|add-ons?|expansions?|extensions?|patches?|patch|fixes?|fix|'
    r'dialogues?|events?|music|audio|sounds?|sfx|bgm|'
    r'core|code|data|assets?|content|maps?|buildings?|interiors?|furniture|clothing|outfits?|'
    r'cp|ftm|ja|at|fs|mfm|pfm|stf|tmxl|sve|rsv|es|npc|'
    r'part\s*\d+|pt\.?\s*\d+|component|module|main|optional|unofficial|updated|redux|1\.6'
    r')$',
    caseSensitive: false,
  );

  static final RegExp _translationSignalReg = RegExp(
    r'(chinese|中文|汉化|漢化|简体|繁体|繁體|\bchs\b|\bcht\b|\bzh[-_]?cn\b|'
    r'korean|한국어|japanese|日本語|russian|русск|spanish|español|'
    r'portuguese|português|french|français|german|deutsch|turkish|türkçe|'
    r'thai|vietnamese|italian|polish|translation|translate|traducción|tradução)',
    caseSensitive: false,
  );

  /// 1. 还原被「游戏内列表名汉化（方案 A）」包裹的纯净英文原名：
  ///    如 `"青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)"`
  ///    -> `"Childhood Sweetheart Caroline - Portrait"`；
  ///    完整支持嵌套括号，如 `"青梅竹马卡洛琳（大修） (Childhood Sweetheart Caroline (Overhaul))"`
  ///    -> `"Childhood Sweetheart Caroline (Overhaul)"`。
  static String extractOriginalEnglishName(String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return '';
    if (!_zhCharReg.hasMatch(trimmed)) return trimmed;

    // 优先解析末尾成对括号（严格匹配方案 A 格式 "$zhClean ($origName)"，支持内部嵌套括号）
    if (trimmed.endsWith(')') || trimmed.endsWith('）')) {
      final closeChar = trimmed[trimmed.length - 1];
      final openChar = closeChar == ')' ? '(' : '（';
      int depth = 0;
      int matchOpenIdx = -1;
      for (int i = trimmed.length - 1; i >= 0; i--) {
        final ch = trimmed[i];
        if (ch == closeChar) {
          depth++;
        } else if (ch == openChar) {
          depth--;
          if (depth == 0) {
            matchOpenIdx = i;
            break;
          }
        }
      }
      if (matchOpenIdx > 0) {
        final inner = trimmed.substring(matchOpenIdx + 1, trimmed.length - 1).trim();
        final latinCount = _latinLetterReg.allMatches(inner).length;
        final zhCount = _zhCharReg.allMatches(inner).length;
        if (latinCount >= 3 && latinCount > zhCount * 2) {
          return inner;
        }
      }
    }

    // 兜底：若末尾还跟了版本号等字符，查找最后一个包含足够英文字母的括号块
    final matches = RegExp(r'[\(（]([^\)）]+)[\)）]').allMatches(trimmed).toList();
    for (final m in matches.reversed) {
      final inner = (m.group(1) ?? '').trim();
      final latinCount = _latinLetterReg.allMatches(inner).length;
      final zhCount = _zhCharReg.allMatches(inner).length;
      if (latinCount >= 4 && latinCount > zhCount * 2) {
        return inner;
      }
    }

    return trimmed;
  }

  /// 清理前导禁用点号、框架方括号标签（如 `[CP]`、`[AT]`、`[FTM]`）与多余空白
  static String stripFrameworkPrefixes(String input) {
    var s = input.trim().replaceFirst(RegExp(r'^\.+'), '').trim();
    // 连续剥离开头的 [CP] / [AT] / (CP) 等标记
    while (true) {
      final next = s
          .replaceFirst(RegExp(r'^\[[^\]]{1,16}\]\s*'), '')
          .replaceFirst(RegExp(r'^\((?:CP|AT|JA|FTM|FS|MFM|PFM|STF|TMXL|NPC|SVE|RSV|DGA)\)\s*', caseSensitive: false), '')
          .trim();
      if (next == s) break;
      s = next;
    }
    return s;
  }

  /// 剥离末尾常见子模块后缀与版本/框架括号，得到 MOD 核心主干名称
  static String stripSubmoduleSuffixes(String input) {
    var s = stripFrameworkPrefixes(input);
    // 去掉结尾的小括号短标签如 (CP) / (Portrait) / (1.6) / (Unofficial)
    s = s
        .replaceAll(
          RegExp(
            r'\s*\((?:cp|at|ja|ftm|fs|sve|rsv|es|portraits?|visuals?|addon|patch|fix|1\.\d+(?:\.\d+)?|v\d+[^)]*|unofficial[^)]*|updated[^)]*)\)',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s*\[[^\]]+\]'), '')
        .trim();
    // 循环剥离尾部 "- Portrait" / "- Addon" / "- CP" 等子包标记（最多剥 3 层）
    for (int i = 0; i < 3; i++) {
      final stripped = s.replaceFirst(_submoduleTailReg, '').trim();
      if (stripped == s || stripped.length < 4) break;
      s = stripped;
    }
    // 去掉孤立尾部连接符与版本号
    s = s
        .replaceAll(RegExp(r'\s+v?\d+\.\d+(?:\.\d+)*\s*$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\s\-–—:|/]+$'), '')
        .trim();
    return s;
  }

  /// 2. 为无 `nexusId` 的本地模组构造从精准到主干的有序 N 网搜索候选关键词
  static List<String> buildSearchCandidates({
    required String rawName,
    String folderName = '',
  }) {
    final candidates = <String>[];
    final seen = <String>{};

    void addCandidate(String raw) {
      final cleaned = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleaned.length < 3) return;
      final key = cleaned.toLowerCase();
      if (seen.add(key)) {
        candidates.add(cleaned);
      }
    }

    final engName = extractOriginalEnglishName(rawName);
    final noPrefix = stripFrameworkPrefixes(engName);
    final noSubSuffix = stripSubmoduleSuffixes(engName);

    // 优先 1：去掉子包后缀后的核心主名（对 "Childhood Sweetheart Caroline - Portrait" 直接出 "Childhood Sweetheart Caroline"）
    addCandidate(noSubSuffix);

    // 优先 2：如果核心主名带分隔符（- / : / |），先提主干段
    final splitHead = noPrefix.split(RegExp(r'\s*[-–—:|]\s*')).first.trim();
    if (splitHead.length >= 4) {
      addCandidate(stripSubmoduleSuffixes(splitHead));
    }

    // 优先 3：去掉所有括号副标题后的完整英文名
    final noParens = noPrefix
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    addCandidate(stripSubmoduleSuffixes(noParens));

    // 优先 4：原始完整英文名（保留精确匹配某些名字本身含后缀的独立 MOD）
    addCandidate(noPrefix);

    // 优先 5：目录名清洗版（有些模组 manifest Name 写得极简如 "CSC"，而目录名保留全名）
    if (folderName.trim().isNotEmpty) {
      final cleanFolder = stripSubmoduleSuffixes(
        extractOriginalEnglishName(folderName)
            .replaceAll(RegExp(r'[_\-]+'), ' '),
      );
      if (_latinLetterReg.allMatches(cleanFolder).length >= 4) {
        addCandidate(cleanFolder);
      }
    }

    // 优先 6：若主干词超过 3 个英文单词，追加前 3 词与前 2 词做宽泛召回兜底
    final coreWords = noSubSuffix
        .replaceAll(RegExp(r'[^A-Za-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (coreWords.length > 3) {
      addCandidate(coreWords.take(3).join(' '));
    }
    if (coreWords.length > 2) {
      final twoWords = coreWords.take(2).join(' ');
      if (twoWords.length >= 6) {
        addCandidate(twoWords);
      }
    }

    return candidates.take(6).toList();
  }

  /// 标准化用于比较的核心名称文本（去括号、去子包后缀、去符号、小写化）
  static String _normalizeCore(String raw) {
    final eng = extractOriginalEnglishName(raw);
    final core = stripSubmoduleSuffixes(eng)
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return core;
  }

  /// 提取标准化作者集合（支持 `"sorkrim AND Solariaze"` / `"A, B"` / `"A & B"`）
  static Set<String> _authorTokens(String author) {
    final cleaned = author.trim().toLowerCase();
    if (cleaned.isEmpty ||
        cleaned == '未知作者' ||
        cleaned == 'unknown' ||
        cleaned == 'community') {
      return const {};
    }
    return cleaned
        .split(RegExp(r'\s*(?:\band\b|&|,|/|;|\+|、)\s*', caseSensitive: false))
        .map((e) => e.replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5_\-]'), '').trim())
        .where((e) => e.length >= 2)
        .toSet();
  }

  static bool _authorsOverlap(String a, String b) {
    final ta = _authorTokens(a);
    final tb = _authorTokens(b);
    if (ta.isEmpty || tb.isEmpty) return false;
    for (final x in ta) {
      for (final y in tb) {
        if (x == y) return true;
        if (x.length >= 4 && y.length >= 4 && (x.contains(y) || y.contains(x))) {
          return true;
        }
      }
    }
    return false;
  }

  static Set<String> _meaningfulWords(String normalized) {
    return normalized
        .split(' ')
        .where((w) => w.length >= 2 && !_stopWords.contains(w))
        .toSet();
  }

  /// 计算两个标准化核心名称的重合得分（0 ~ 100）
  static int _coreNameScore(String aCore, String bCore) {
    if (aCore.isEmpty || bCore.isEmpty) return 0;
    if (aCore == bCore) return 100;

    final shorter = aCore.length <= bCore.length ? aCore : bCore;
    final longer = aCore.length <= bCore.length ? bCore : aCore;
    if (shorter.length >= 6 && longer.contains(shorter)) {
      final ratio = shorter.length / longer.length;
      return ratio >= 0.55 ? 88 : 76;
    }

    final wa = _meaningfulWords(aCore);
    final wb = _meaningfulWords(bCore);
    if (wa.isEmpty || wb.isEmpty) return 0;
    final inter = wa.intersection(wb).length;
    if (inter == 0) return 0;

    final minSize = math.min(wa.length, wb.length);
    final maxSize = math.max(wa.length, wb.length);
    final coverRatio = inter / minSize;
    final jaccard = inter / (wa.length + wb.length - inter);

    if (minSize >= 2 && coverRatio == 1.0) {
      return 82;
    }
    if (inter >= 2 && (coverRatio >= 0.66 || jaccard >= 0.5)) {
      return (58 + (jaccard * 30).round()).clamp(58, 86);
    }
    if (inter == 1 && maxSize == 1 && wa.first.length >= 5) {
      return 78;
    }
    return 0;
  }

  /// 提取 SMAPI UniqueID 前两段（如 `sorkrim.CSC.Portrait` -> `sorkrim.csc`）用于识别同合集子包
  static String _uniqueIdFamilyPrefix(String uniqueId) {
    final parts = uniqueId
        .trim()
        .toLowerCase()
        .split('.')
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.length < 2) return '';
    return '${parts[0]}.${parts[1]}';
  }

  /// 3. 本地零网络反查真实 `nexusId`：
  ///    优先比对同目录已安装兄弟模组（完美解决大包拆出的子模块无 UpdateKeys 问题），
  ///    再比对本机下载记录、浏览历史与收藏清单。
  static int resolveLocalNexusId({
    required LocalModMeta target,
    required List<LocalModMeta> allLocalMods,
    List<DownloadedModRecord> downloads = const [],
    List<Map<String, dynamic>> browsingHistory = const [],
    List<Map<String, dynamic>> favoriteItems = const [],
    String? zhName,
  }) {
    if (target.nexusId > 0) return target.nexusId;

    final targetCore = _normalizeCore(target.name);
    final targetFolderCore = _normalizeCore(target.folderName);
    final targetUidFamily = _uniqueIdFamilyPrefix(target.uniqueId);
    final targetZhClean = (zhName ?? '').trim().toLowerCase();

    int bestId = 0;
    int bestScore = 0;

    void consider(int candidateId, int score) {
      if (candidateId <= 0) return;
      if (score > bestScore) {
        bestScore = score;
        bestId = candidateId;
      }
    }

    // 第一顺位：同目录已装兄弟模组（带 nexusId > 0）
    for (final sibling in allLocalMods) {
      if (sibling.nexusId <= 0 || sibling.folderName == target.folderName) {
        continue;
      }
      final sibCore = _normalizeCore(sibling.name);
      final nameScore = math.max(
        _coreNameScore(targetCore, sibCore),
        _coreNameScore(targetFolderCore, sibCore),
      );
      final sameAuthor = _authorsOverlap(target.author, sibling.author);
      final sibUidFamily = _uniqueIdFamilyPrefix(sibling.uniqueId);
      final sameUidFamily = targetUidFamily.isNotEmpty &&
          sibUidFamily.isNotEmpty &&
          targetUidFamily == sibUidFamily;

      // 防止误连到毫不相干的同作者其他 MOD：至少要有名称重合或同 UniqueID 家族
      if (nameScore == 0 && !sameUidFamily) continue;
      int total = nameScore;
      if (sameAuthor) total += 35;
      if (sameUidFamily) total += 45;

      // 强判定：总分 >= 90 才视为可信兄弟命中
      if (total >= 90) {
        consider(sibling.nexusId, total + 15);
      }
    }
    if (bestId > 0) return bestId;

    // 第二顺位：本机下载记录（用户从星露谷NW下载的压缩包一定留有 modId）
    for (final rec in downloads) {
      if (rec.modId <= 0) continue;
      final recNameCore = _normalizeCore(rec.modName);
      final recFileCore = _normalizeCore(rec.fileName);
      int score = math.max(
        math.max(
          _coreNameScore(targetCore, recNameCore),
          _coreNameScore(targetCore, recFileCore),
        ),
        math.max(
          _coreNameScore(targetFolderCore, recNameCore),
          _coreNameScore(targetFolderCore, recFileCore),
        ),
      );
      if (score == 0 &&
          targetZhClean.length >= 4 &&
          rec.modName.toLowerCase().contains(targetZhClean)) {
        score = 84;
      }
      if (score >= 76) {
        consider(rec.modId, score);
      }
    }

    // 第三顺位：浏览历史与收藏清单（含英文 rawName 与 author，精确度极高）
    for (final item in [...browsingHistory, ...favoriteItems]) {
      final id = int.tryParse(item['modId']?.toString() ?? '') ?? 0;
      if (id <= 0) continue;
      final rawName = (item['rawName'] ?? item['name'] ?? '').toString();
      final dispName = (item['name'] ?? '').toString();
      final author = (item['author'] ?? '').toString();

      final itemCore = _normalizeCore(rawName);
      int nameScore = math.max(
        _coreNameScore(targetCore, itemCore),
        _coreNameScore(targetFolderCore, itemCore),
      );
      if (nameScore == 0 &&
          targetZhClean.length >= 4 &&
          dispName.toLowerCase().contains(targetZhClean)) {
        nameScore = 82;
      }
      if (nameScore == 0) continue;
      final sameAuthor = _authorsOverlap(target.author, author);
      final total = nameScore + (sameAuthor ? 35 : 0);
      if (total >= 80) {
        consider(id, total);
      }
    }

    return bestId;
  }

  /// 4. 对 N 网远程搜索返回结果进行「名称主干 + 作者重合 + 语种防误跳」综合打分，挑出最精准匹配
  static NexusMod? pickBestRemoteMatch({
    required LocalModMeta target,
    required List<NexusMod> candidates,
  }) {
    if (candidates.isEmpty) return null;
    final targetCore = _normalizeCore(target.name);
    final targetFolderCore = _normalizeCore(target.folderName);
    final targetEng = extractOriginalEnglishName(target.name);
    final targetIsTranslation = _translationSignalReg.hasMatch(targetEng) ||
        _translationSignalReg.hasMatch(target.folderName);

    NexusMod? best;
    int bestScore = 0;

    for (final mod in candidates) {
      if (mod.modId <= 0) continue;
      final candCore = _normalizeCore(mod.name);
      final nameScore = math.max(
        _coreNameScore(targetCore, candCore),
        _coreNameScore(targetFolderCore, candCore),
      );
      final sameAuthor = _authorsOverlap(target.author, mod.author);
      final candIsTranslation = _translationSignalReg.hasMatch(mod.name);

      int score = nameScore;
      if (sameAuthor) score += 60;
      if (candIsTranslation && !targetIsTranslation) {
        score -= 45;
      } else if (candIsTranslation && targetIsTranslation) {
        score += 20;
      }
      if (mod.endorsements > 0) {
        score += math.min(12, (math.log(mod.endorsements + 1) * 1.5).round());
      }

      if (score > bestScore) {
        bestScore = score;
        best = mod;
      }
    }

    // 阈值保护：避免完全无关的 MOD 被误判匹配
    return bestScore >= 55 ? best : null;
  }

  /// 5. 将 N 网原始英文分类名映射为 MOD 广场对应的中文大类 ID（无匹配返回 null）
  static String? mapRawNexusCategoryToGroupId(String? rawCategory) {
    if (rawCategory == null) return null;
    final key = rawCategory.trim().toLowerCase();
    if (key.isEmpty) return null;
    return _rawCategoryToGroupId[key];
  }

  /// 6. 确定本地已安装 MOD 所属的大厅分类大类 ID：
  ///    优先使用 N 网官方真实分类（与 MOD 广场 100% 统一）；暂未缓存时采用零延迟启发式归类兜底。
  static String classifyCategoryGroupId({
    required LocalModMeta mod,
    String? rawNexusCategory,
  }) {
    final officialGroup = mapRawNexusCategoryToGroupId(rawNexusCategory);
    if (officialGroup != null) return officialGroup;

    final engName = extractOriginalEnglishName(mod.name);
    final hay = '${mod.name} $engName ${mod.folderName} ${mod.description} ${mod.uniqueId}'
        .toLowerCase();
    final deps = mod.dependencyUniqueIds.map((e) => e.toLowerCase()).toList();
    final uidLower = mod.uniqueId.toLowerCase();

    // 1) 前置与工具（核心框架/底层库/配置工具）
    if (RegExp(
      r'\b(content patcher|spacecore|generic mod config menu|gmcm|farm type manager|'
      r'alternative textures|fashion sense|json assets|mail framework|shop tile framework|'
      r'custom companions|expanded preconditions|custom npc exclusions|pytk|tmxloader|tmxl|'
      r'dynamic game assets|producer framework|quest framework|extra map layers|'
      r'save backup|console commands|error handler|calcifer|unlockable bundles|'
      r'framework|library|toolkit|modding tool|core api|loader)\b',
    ).hasMatch(hay) ||
        uidLower.contains('framework') ||
        uidLower.contains('spacecore') ||
        uidLower.contains('contentpatcher') ||
        uidLower.contains('genericmodconfigmenu')) {
      return 'tools';
    }

    // 2) 人物与肖像（立绘/肖像/NPC外观/服装/发型/恋爱角色美化）
    if (RegExp(
      r'(portrait|肖像|立绘|clothing|outfit|fashion|hairstyle|hair\b|hat\b|hats\b|dress|'
      r'seasonal\s+outfits|villager|spouse|romance|marriage|dateable|character\s+sprite|'
      r'服装|发型|捏脸|主角外观|人物外观)',
    ).hasMatch(hay) ||
        deps.any((d) => d.contains('fashionsense'))) {
      return 'characters';
    }

    // 3) 扩展与剧情（大型扩展/城镇/新角色/对话/剧情事件）
    if (RegExp(
      r'(expanded|\bsve\b|ridgeside|\brsv\b|east scarp|sunberry|mount vapius|zuzu|'
      r'passerby|expansion|overhaul|dialogue|heart event|events?\b|new location|'
      r'new character|new npc|story|quest|扩展|大修|剧情|对话|事件|新城镇|新地图)',
    ).hasMatch(hay)) {
      return 'expansions';
    }

    // 4) 画面与美化（配色/重绘/建筑/家具/室内/界面美化/音效音乐）
    if (RegExp(
      r'(recolor|retexture|palette|visual|graphics|interface|\bui\b|\bhud\b|theme|font|'
      r'building|buildings|interior|interiors|furniture|decor|wallpaper|flooring|'
      r'foliage|tree|grass|water|audio|music|sound|\bbgm\b|\bsfx\b|medieval|earthy|'
      r'vibrant|pastel|aesthetic|美化|建筑|家具|室内|界面|贴图|配色|音效|音乐)',
    ).hasMatch(hay) ||
        deps.any((d) => d.contains('alternativetextures'))) {
      return 'visuals';
    }

    // 5) 农场与物产（农场地图/温室/作物/种子/料理/物品/动物/宠物/马匹）
    if (RegExp(
      r'(farm\b|greenhouse|shed|barn|coop|crop|crops|seed|fruit|vegetable|flower|'
      r'recipe|cooking|artisan|item|items|animal|livestock|cow|chicken|pig|sheep|duck|goat|'
      r'horse|pet|cat|dog|forage|cornucopia|农场|温室|作物|农作物|动物|宠物|马匹|物品|料理|食谱)',
    ).hasMatch(hay) ||
        deps.any((d) => d.contains('jsonassets') || d.contains('cornucopia'))) {
      return 'farm';
    }

    // 6) 实用与玩法（功能插件/自动化/背包/钓鱼/电梯/作弊/便捷功能，或含 .dll 代码插件）
    if (RegExp(
      r'(automate|tractor|chests anywhere|lookup anything|info suite|\bcjb\b|cheat|'
      r'speed|time|fishing|elevator|combat|skill|backpack|inventory|harvest|scythe|'
      r'sprinkler|craft|shop|shipping|teleport|warp|stamina|energy|mining|skull cavern|'
      r'combine machines|better\s+|fast\s+|instant\s+|skip\s+|auto\s+|'
      r'实用|功能|自动|钓鱼|背包|电梯|拖拉机|作弊|收割|加速)',
    ).hasMatch(hay) ||
        mod.hasDll) {
      return 'gameplay';
    }

    // 7) 其余默认归入「其他综合」（含纯独立汉化包等）
    return 'misc';
  }
}
