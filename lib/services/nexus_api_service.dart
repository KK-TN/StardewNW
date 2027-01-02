import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import '../models/mod_models.dart';
import 'app_update_service.dart';
import 'local_mod_health_service.dart';
import 'system_proxy_service.dart';

/// Nexus Mods 接口服务（基于 v2 GraphQL 公开接口 + v1 会员直链接口）
class NexusApiService {
  static const int stardewGameId = 1303;
  static const String stardewDomain = 'stardewvalley';
  static const String _graphqlUrl = 'https://api.nexusmods.com/v2/graphql';

  late final Dio _dio;
  AppSettings _currentSettings = const AppSettings();
  final Map<String, ({DateTime ts, Map<String, dynamic> data})> _queryCache = {};

  NexusApiService() {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 25),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'User-Agent': 'StardewNW/1.0.0',
        },
      ),
    );
  }

  /// 根据用户设置同步更新代理和 API Key 配置（Windows 自动检测并接管系统代理）
  void applySettings(AppSettings settings) {
    _currentSettings = settings;
    SystemProxyService.applyGlobalOverrides(settings);
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.findProxy =
            (uri) => SystemProxyService.findProxyForUri(uri, settings);
        return client;
      },
    );
  }

  /// 获取底层 Dio 实例（供下载器复用代理配置）
  Dio get dio => _dio;

  Map<String, String> _authHeaders() {
    final key = _currentSettings.nexusApiKey.trim();
    if (key.isEmpty) return const {};
    return {'apikey': key};
  }

  /// 分页查询星露谷 MOD 列表（支持大类筛选、排序、关键词搜索）
  Future<ModPageResult> fetchMods({
    ModCategoryGroup? categoryGroup,
    ModSortOption sort = ModSortOption.endorsements,
    String keyword = '',
    int offset = 0,
    int count = 20,
  }) async {
    final filterParts = <String>[
      'op: AND',
      'gameId: { value: "$stardewGameId", op: EQUALS }',
      if (!_currentSettings.showAdultContent)
        'adultContent: { value: false, op: EQUALS }',
    ];

    final trimmedKeyword = keyword.trim();
    if (trimmedKeyword.isNotEmpty) {
      final safeKw = _escapeGraphql(trimmedKeyword);
      filterParts.add('name: { value: "$safeKw", op: WILDCARD }');
    }

    if (categoryGroup != null && categoryGroup.nexusCategories.isNotEmpty) {
      final catValues = categoryGroup.nexusCategories
          .map((c) => '{ value: "${_escapeGraphql(c)}", op: EQUALS }')
          .join(', ');
      filterParts.add('filter: [{ op: OR, categoryName: [$catValues] }]');
    }

    final query = '''
    query FetchStardewMods {
      mods(
        filter: { ${filterParts.join(', ')} }
        sort: [{ ${sort.graphqlField}: { direction: ${sort.direction} } }]
        offset: $offset
        count: $count
      ) {
        totalCount
        nodes {
          modId
          name
          summary
          author
          version
          pictureUrl
          thumbnailUrl
          endorsements
          downloads
          updatedAt
          createdAt
          adultContent
          modCategory {
            id
            name
          }
          tags {
            name
          }
        }
      }
    }
    ''';

    final data = await _postGraphql(query);
    final modsObj = data['mods'] as Map<String, dynamic>? ?? const {};
    final totalCount =
        int.tryParse(modsObj['totalCount']?.toString() ?? '') ?? 0;
    final nodes = modsObj['nodes'] as List<dynamic>? ?? const [];
    final list = nodes
        .whereType<Map<String, dynamic>>()
        .map(NexusMod.fromJson)
        .toList();

    return ModPageResult(mods: list, totalCount: totalCount);
  }

  /// 批量按 MOD 编号列表轻量查询官方原始分类名（采用 N 网官方原生 legacyMods 批量接口，单次查 25 个）
  Future<Map<int, String>> fetchModCategoriesByIds(List<int> modIds) async {
    final uniqueIds = modIds.where((id) => id > 0).toSet().toList();
    if (uniqueIds.isEmpty) return const {};

    final result = <int, String>{};
    const batchSize = 25;
    for (int i = 0; i < uniqueIds.length; i += batchSize) {
      final chunk = uniqueIds.sublist(
        i,
        (i + batchSize) > uniqueIds.length ? uniqueIds.length : i + batchSize,
      );
      final idsArg = chunk
          .map((id) => '{ gameId: $stardewGameId, modId: $id }')
          .join(', ');
      final query = '''
      query FetchModCategoriesBatch {
        legacyMods(ids: [$idsArg], count: ${chunk.length}) {
          nodes {
            modId
            modCategory {
              name
            }
          }
        }
      }
      ''';
      try {
        final data = await _postGraphql(query);
        final nodes =
            (data['legacyMods']?['nodes'] as List<dynamic>?) ?? const [];
        for (final node in nodes) {
          if (node is! Map<String, dynamic>) continue;
          final id = int.tryParse(node['modId']?.toString() ?? '') ?? 0;
          final cat = (node['modCategory']?['name'] ?? '').toString().trim();
          if (id > 0 && cat.isNotEmpty) {
            result[id] = cat;
          }
        }
      } catch (_) {
        // 单批网络异常不影响已查到的数据与离线分类兜底
      }
    }
    return result;
  }

  /// 批量按 MOD 编号列表轻量查询远端最新版本、更新时间、名称与分类
  /// （采用 N 网官方原生 legacyMods 批量接口，每批 25 个且支持单批容灾，不因个别无效 ID 或单次网络抖动导致全盘失败）
  Future<
      Map<
          int,
          ({
            int modId,
            String name,
            String version,
            String categoryName,
            DateTime? updatedAt,
          })>> fetchModVersionsByIds(List<int> modIds) async {
    final uniqueIds = modIds.where((id) => id > 0).toSet().toList();
    if (uniqueIds.isEmpty) return const {};

    final result = <int,
        ({
          int modId,
          String name,
          String version,
          String categoryName,
          DateTime? updatedAt,
        })>{};
    const batchSize = 25;
    int successBatches = 0;
    Object? firstError;

    for (int i = 0; i < uniqueIds.length; i += batchSize) {
      final chunk = uniqueIds.sublist(
        i,
        (i + batchSize) > uniqueIds.length ? uniqueIds.length : i + batchSize,
      );
      final idsArg = chunk
          .map((id) => '{ gameId: $stardewGameId, modId: $id }')
          .join(', ');
      final query = '''
      query FetchModVersionsBatch {
        legacyMods(ids: [$idsArg], count: ${chunk.length}) {
          nodes {
            modId
            name
            version
            updatedAt
            modCategory {
              name
            }
          }
        }
      }
      ''';
      try {
        final data = await _postGraphql(query);
        successBatches++;
        final nodes =
            (data['legacyMods']?['nodes'] as List<dynamic>?) ?? const [];
        for (final node in nodes) {
          if (node is! Map<String, dynamic>) continue;
          final id = int.tryParse(node['modId']?.toString() ?? '') ?? 0;
          if (id <= 0) continue;
          result[id] = (
            modId: id,
            name: (node['name'] ?? '').toString().trim(),
            version: (node['version'] ?? '').toString().trim(),
            categoryName: (node['modCategory']?['name'] ?? '').toString().trim(),
            updatedAt: DateTime.tryParse(node['updatedAt']?.toString() ?? ''),
          );
        }
      } catch (e) {
        firstError ??= e;
      }
      // 多批次间微延迟，防止 100+ 模组连续并发触发 N 网限流
      if (i + batchSize < uniqueIds.length) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
      }
    }

    if (successBatches == 0 && firstError != null) {
      throw firstError;
    }
    return result;
  }

  /// 调用 SMAPI 官方更新检测 API（https://smapi.io/api/v3.0/mods）：
  /// 按每个模组的 UniqueID + 本地版本号 + 原始 UpdateKeys 批量权威核验（内置社区人工版本纠错表与 @subkey 精确校验）。
  /// 若网络受限或超时则静默返回空映射，由上层无缝回退至 N 网核验通道，绝不阻塞主流程。
  Future<Map<String, SmapiOfficialUpdateResult>> fetchSmapiOfficialUpdates(
    List<LocalModHealthInput> mods,
  ) async {
    final payloadMods = <Map<String, dynamic>>[];
    final seenUid = <String>{};
    for (final m in mods) {
      final uid = m.uniqueId.trim();
      final ver = m.version.trim();
      if (uid.isEmpty || ver.isEmpty || ver == '-') continue;
      final lower = uid.toLowerCase();
      if (!seenUid.add(lower)) continue;
      final keys = <String>[
        ...m.updateKeys.where((k) => k.trim().isNotEmpty),
        if (m.updateKeys.isEmpty && m.authoritativeNexusId > 0)
          'Nexus:${m.authoritativeNexusId}',
      ];
      payloadMods.add({
        'id': uid,
        'installedVersion': ver,
        if (keys.isNotEmpty) 'updateKeys': keys,
      });
    }
    if (payloadMods.isEmpty) return const {};

    final out = <String, SmapiOfficialUpdateResult>{};
    const chunkSize = 150;
    for (int i = 0; i < payloadMods.length; i += chunkSize) {
      final chunk = payloadMods.sublist(
        i,
        (i + chunkSize) > payloadMods.length ? payloadMods.length : i + chunkSize,
      );
      try {
        final resp = await _dio.post<dynamic>(
          'https://smapi.io/api/v3.0/mods',
          data: {
            'mods': chunk,
            'apiVersion': '4.1.10',
            'gameVersion': '1.6.15',
            'platform': Platform.isAndroid ? 'Android' : 'Windows',
            'includeExtendedMetadata': false,
          },
          options: Options(
            sendTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 14),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'User-Agent': 'StardewNW/${AppUpdateService.currentVersion}',
            },
          ),
        );
        final list = resp.data;
        if (list is! List) continue;
        for (final item in list) {
          if (item is! Map) continue;
          final id = (item['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final errors = item['errors'] as List<dynamic>? ?? const [];
          final sug = item['suggestedUpdate'];
          String? sugVer;
          String? sugUrl;
          if (sug is Map) {
            final v = (sug['version'] ?? '').toString().trim();
            if (v.isNotEmpty) sugVer = v;
            final u = (sug['url'] ?? '').toString().trim();
            if (u.isNotEmpty) sugUrl = u;
          }
          // 若 SMAPI 返回了具体报错（如找不到任何更新源/网络错误）且未给出 suggestedUpdate，则不标记为权威，交由 N 网兜底
          final isAuth = errors.isEmpty || sugVer != null;
          out[id.toLowerCase()] = SmapiOfficialUpdateResult(
            uniqueId: id,
            authoritative: isAuth,
            suggestedVersion: sugVer,
            updateUrl: sugUrl,
          );
        }
      } catch (_) {
        // SMAPI 官网偶发波动或不可达时静默忽略，让 N 网 + modFiles 通道完整兜底
      }
    }
    return out;
  }

  /// 从 MOD 英文名中提取最具主题区分度的 1~2 个核心关键词（供「类似 MOD」推荐检索）
  static List<String> extractSimilarityKeywords(String rawName) {
    final cleaned = rawName
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ');
    const stopWords = {
      'the', 'and', 'for', 'with', 'from', 'into', 'that', 'this', 'your',
      'are', 'not', 'all', 'new', 'old', 'mod', 'mods', 'stardew', 'valley',
      'sdv', 'smapi', 'content', 'patcher', 'patch', 'patches', 'updated',
      'update', 'return', 'better', 'more', 'most', 'custom', 'framework',
      'redux', 'remake', 'revised', 'reborn', 'version', 'pack', 'packs',
      'collection', 'simple', 'easy', 'enhanced', 'improved', 'extended',
      'expanded', 'official', 'unofficial', 'fixed', 'fix', 'fixes', 'menu',
      'config', 'generic', 'api', 'core', 'lib', 'library', 'helper',
      'overhaul', 'reimagined', 'retexture', 'recolor', 'style', 'edition',
      'plus', 'pro', 'lite', 'mini', 'mega', 'super', 'ultra', 'continued',
      'fork', 'port', 'compatible', 'compatibility', '1.6', '1.5',
    };
    const shortTopicWords = {
      'npc', 'map', 'pet', 'cat', 'dog', 'hat', 'bed', 'hud', 'gem', 'bee',
      'pig', 'cow', 'ore', 'axe', 'hoe', 'ui', 'xp', 'bus', 'car', 'bar',
    };

    final tokens = <String>[];
    final seen = <String>{};
    for (final raw in cleaned.split(RegExp(r'\s+'))) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      final lower = t.toLowerCase();
      if (RegExp(r'^\d+(\.\d+)*$').hasMatch(lower)) continue;
      if (stopWords.contains(lower)) continue;
      if (lower.length < 4 && !shortTopicWords.contains(lower)) continue;
      if (seen.add(lower)) {
        tokens.add(t);
      }
    }
    // 优先长度更具体、区分度更高的主题词，取前 2 个
    tokens.sort((a, b) => b.length.compareTo(a.length));
    return tokens.take(2).toList();
  }

  /// 智能搜索与当前 MOD 相似的 MOD（主题关键词多路召回 + 同精确细分分类兜底 + 相关性综合排序）
  Future<List<NexusMod>> fetchSimilarMods(
    NexusMod target, {
    int limit = 16,
  }) async {
    final keywords = extractSimilarityKeywords(target.name);
    final futures = <Future<({String source, List<NexusMod> mods})>>[];

    if (keywords.isNotEmpty) {
      futures.add(
        fetchMods(
          keyword: keywords[0],
          sort: ModSortOption.endorsements,
          count: 14,
        )
            .then((r) => (source: 'kw1', mods: r.mods))
            .catchError((_) => (source: 'kw1', mods: const <NexusMod>[])),
      );
    }
    if (keywords.length >= 2) {
      futures.add(
        fetchMods(
          keyword: keywords[1],
          sort: ModSortOption.endorsements,
          count: 10,
        )
            .then((r) => (source: 'kw2', mods: r.mods))
            .catchError((_) => (source: 'kw2', mods: const <NexusMod>[])),
      );
    }
    if (target.categoryName.trim().isNotEmpty) {
      final exactCatGroup = ModCategoryGroup(
        id: 'exact_similar',
        label: target.categoryName,
        iconName: 'category',
        nexusCategories: [target.categoryName],
      );
      futures.add(
        fetchMods(
          categoryGroup: exactCatGroup,
          sort: ModSortOption.endorsements,
          count: 18,
        )
            .then((r) => (source: 'cat', mods: r.mods))
            .catchError((_) => (source: 'cat', mods: const <NexusMod>[])),
      );
    }

    if (futures.isEmpty) return const [];
    final batches = await Future.wait(futures);

    final byId = <int, NexusMod>{};
    final scores = <int, int>{};
    final targetCatLower = target.categoryName.trim().toLowerCase();
    final targetAuthorLower = target.author.trim().toLowerCase();

    for (final batch in batches) {
      final baseScore = switch (batch.source) {
        'kw1' => 100,
        'kw2' => 60,
        _ => 30,
      };
      for (final m in batch.mods) {
        if (m.modId <= 0 || m.modId == target.modId) continue;
        byId[m.modId] = m;
        int add = baseScore;
        if (targetCatLower.isNotEmpty &&
            m.categoryName.trim().toLowerCase() == targetCatLower) {
          add += 35;
        }
        if (targetAuthorLower.isNotEmpty &&
            m.author.trim().toLowerCase() == targetAuthorLower) {
          add += 20;
        }
        scores[m.modId] = (scores[m.modId] ?? 0) + add;
      }
    }

    final ranked = byId.values.toList()
      ..sort((a, b) {
        final sa = scores[a.modId] ?? 0;
        final sb = scores[b.modId] ?? 0;
        if (sa != sb) return sb.compareTo(sa);
        return b.endorsements.compareTo(a.endorsements);
      });
    return ranked.take(limit).toList();
  }

  /// 精准提取用于搜索配套汉化包的 MOD 核心英文主名（去除 [CP]/[AT] 前缀、括号副标题与版本后缀）
  static String extractCoreNameForTranslationSearch(String rawName) {
    var s = rawName
        .replaceAll(RegExp(r'^\[[^\]]+\]\s*'), '')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\b1\.\d+(\.\d+)?\b'), ' ')
        .replaceAll(RegExp(r'\bv\d+(\.\d+)*\b', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'[\-_:|/]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (s.isEmpty) return rawName.trim();
    // 过长副标题取前面最具代表性的 4 个核心词，避免因标点/副标题微差漏召回
    final words = s.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.length > 4) {
      return words.take(4).join(' ');
    }
    return s;
  }

  /// 多路精准搜索指定 MOD 在 N 网的配套中文汉化包：
  /// 1. GraphQL 精准组合检索（原 MOD 核心名 + Chinese/中文/汉化/CHS/CN/繁体），按赞赏排序；
  /// 2. 融合 N 网反向依赖表（modsRequiringThisMod）里的衍生中文翻译 MOD；
  /// 3. 过滤已删除/废弃条目并按名称贴合度 + 赞赏数综合排序。
  Future<List<NexusMod>> fetchChineseTranslations({
    required String modName,
    int? sourceModId,
    List<ModRequirement> requiringMods = const [],
    int limit = 15,
  }) async {
    final coreName = extractCoreNameForTranslationSearch(modName);
    final byId = <int, NexusMod>{};
    final scores = <int, int>{};

    final zhKeywords = [
      'Chinese',
      '中文',
      '汉化',
      '漢化',
      '简体',
      '繁體',
      'CHS',
      'CHT',
      'CN',
    ];

    Future<List<NexusMod>> queryByCore(String term) async {
      final safeCore = _escapeGraphql(term.trim());
      if (safeCore.length < 3) return const [];
      final zhOrFilters = zhKeywords
          .map((kw) => '{ value: "${_escapeGraphql(kw)}", op: WILDCARD }')
          .join(', ');
      final adultFilter = !_currentSettings.showAdultContent
          ? 'adultContent: { value: false, op: EQUALS },'
          : '';
      final q = '''
      query FetchChineseTranslations {
        mods(
          filter: {
            op: AND
            gameId: { value: "$stardewGameId", op: EQUALS }
            $adultFilter
            name: { value: "$safeCore", op: WILDCARD }
            filter: [{ op: OR, name: [$zhOrFilters] }]
          }
          sort: [{ endorsements: { direction: DESC } }]
          count: 20
        ) {
          nodes {
            modId
            name
            summary
            author
            version
            pictureUrl
            thumbnailUrl
            endorsements
            downloads
            updatedAt
            createdAt
            adultContent
            modCategory {
              id
              name
            }
            tags {
              name
            }
          }
        }
      }
      ''';
      try {
        final data = await _postGraphql(q);
        final nodes = (data['mods']?['nodes'] as List<dynamic>?) ?? const [];
        return nodes
            .whereType<Map<String, dynamic>>()
            .map(NexusMod.fromJson)
            .toList();
      } catch (_) {
        return const [];
      }
    }

    // 1. 构造搜索词：完整核心名；若超 2 个词再并一个精简 2 词兜底（防止原名太长漏召回）
    final searchFutures = <Future<List<NexusMod>>>[queryByCore(coreName)];
    final words = coreName.split(' ').where((w) => w.length >= 2).toList();
    if (words.length >= 3) {
      searchFutures.add(queryByCore(words.take(2).join(' ')));
    }

    final batches = await Future.wait(searchFutures);
    final coreLower = coreName.toLowerCase();

    void registerCandidate(NexusMod m, {int bonus = 0}) {
      if (m.modId <= 0) return;
      if (sourceModId != null && m.modId == sourceModId) return;
      final lowerName = m.name.toLowerCase();
      if (lowerName.contains('- deleted') ||
          lowerName.contains('(deleted)') ||
          lowerName.contains('obsolete') ||
          lowerName.contains('abandoned')) {
        return;
      }
      byId[m.modId] = m;

      int score = bonus;
      // 名称完整包含核心原名 + 明确汉化词：权重最高（如 "Stardew Valley Expanded - Chinese"）
      if (lowerName.contains(coreLower)) score += 120;
      if (RegExp(
        r'(chinese|中文|汉化|漢化|简体|繁体|繁體|\bchs\b|\bcht\b|\bzh\b|\bcn\b)',
        caseSensitive: false,
      ).hasMatch(m.name)) {
        score += 80;
      }
      // 名称简洁（不是某某附属子 MOD 的汉化）优先排最前
      if (m.name.length <= coreName.length + 28) {
        score += 55;
      }
      // 避免把「图片汉化」压在主文本汉化上面，但仍排在靠前位置
      if (lowerName.contains('image translation') ||
          lowerName.contains('图片汉化')) {
        score -= 15;
      }
      if ((scores[m.modId] ?? -9999) < score) {
        scores[m.modId] = score;
      }
    }

    for (int i = 0; i < batches.length; i++) {
      for (final m in batches[i]) {
        registerCandidate(m, bonus: i == 0 ? 40 : 10);
      }
    }

    // 2. 融合反向依赖表（modsRequiringThisMod）里的衍生中文翻译 MOD
    final zhReqPattern = RegExp(
      r'(chinese|中文|汉化|漢化|简体|繁体|繁體|\bchs\b|\bcht\b|\bzh[-_]?cn\b|\bcn\s+trans)',
      caseSensitive: false,
    );
    for (final req in requiringMods) {
      final rid = req.modId;
      if (rid == null || rid <= 0 || byId.containsKey(rid)) continue;
      if (sourceModId != null && rid == sourceModId) continue;
      final hay = '${req.modName} ${req.notes}';
      if (!zhReqPattern.hasMatch(hay)) continue;
      final lower = req.modName.toLowerCase();
      if (lower.contains('- deleted') ||
          lower.contains('obsolete') ||
          lower.contains('abandoned')) {
        continue;
      }
      registerCandidate(
        NexusMod(
          modId: rid,
          name: req.modName,
          summary: req.notes.isNotEmpty ? req.notes : '来自 N 网官方反向依赖表（配套汉化）',
          description: '',
          author: '社区汉化作者',
          version: '',
          pictureUrl: '',
          endorsements: 0,
          downloads: 0,
          categoryName: 'Translation',
          updatedAt: null,
          createdAt: null,
          tags: const ['Chinese'],
        ),
        bonus: 50,
      );
    }

    final ranked = byId.values.toList()
      ..sort((a, b) {
        final sa = scores[a.modId] ?? 0;
        final sb = scores[b.modId] ?? 0;
        if (sa != sb) return sb.compareTo(sa);
        return b.endorsements.compareTo(a.endorsements);
      });
    return ranked.take(limit).toList();
  }

  /// 按 MOD 编号精确获取完整详情（含完整描述、前置依赖列表）
  Future<NexusMod?> fetchModDetail(int modId) async {
    final query = '''
    query FetchModDetail {
      mods(
        filter: {
          gameId: { value: "$stardewGameId", op: EQUALS }
          modId: { value: "$modId", op: EQUALS }
        }
        count: 1
      ) {
        nodes {
          modId
          uid
          name
          summary
          description
          author
          version
          pictureUrl
          thumbnailUrl
          endorsements
          downloads
          updatedAt
          createdAt
          adultContent
          viewerEndorsed
          modCategory {
            id
            name
          }
          tags {
            name
          }
          modRequirements {
            nexusRequirements(count: 30) {
              nodes {
                id
                modId
                modName
                notes
                url
                externalRequirement
              }
            }
            modsRequiringThisMod(count: 100) {
              nodes {
                id
                modId
                modName
                notes
                url
                externalRequirement
              }
            }
          }
        }
      }
    }
    ''';

    final data = await _postGraphql(query);
    final nodes = (data['mods']?['nodes'] as List<dynamic>?) ?? const [];
    if (nodes.isEmpty || nodes.first is! Map<String, dynamic>) {
      return null;
    }
    return NexusMod.fromJson(nodes.first as Map<String, dynamic>);
  }

  /// 已绑定 API Key 时直接调用 Nexus Mods 官方 v1 REST 接口同步点赞 / 取消赞
  Future<ModEndorseResult> endorseModWithApiKey({
    required int modId,
    required String version,
    required bool endorse,
  }) async {
    final apiKey = _currentSettings.nexusApiKey.trim();
    if (apiKey.isEmpty) {
      return const ModEndorseResult(
        success: false,
        endorsed: false,
        errorCode: 'no_api_key',
        message: '未配置 API Key',
      );
    }
    final action = endorse ? 'endorse' : 'abstain';
    final url =
        'https://api.nexusmods.com/v1/games/$stardewDomain/mods/$modId/$action.json';
    try {
      final resp = await _dio.post(
        url,
        data: version.trim().isNotEmpty
            ? 'version=${Uri.encodeQueryComponent(version.trim())}'
            : '',
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: {'apikey': apiKey},
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final data = resp.data;
      final statusStr = (data is Map ? data['status'] : '').toString().toLowerCase();
      final msgStr = (data is Map ? data['message'] : '').toString();
      if (resp.statusCode != null && resp.statusCode! >= 200 && resp.statusCode! < 300) {
        if (endorse && (statusStr == 'endorsed' || statusStr.isEmpty)) {
          _queryCache.clear();
          return const ModEndorseResult(
            success: true,
            endorsed: true,
            message: '已点赞并同步至 N 网原作者！感谢支持作者创作 👍',
          );
        }
        if (!endorse && (statusStr == 'abstained' || statusStr.isEmpty)) {
          _queryCache.clear();
          return const ModEndorseResult(
            success: true,
            endorsed: false,
            message: '已取消对该 MOD 的点赞。',
          );
        }
      }
      return ModEndorseResult.fromRawError(
        msgStr.isNotEmpty ? msgStr : statusStr,
        targetEndorse: endorse,
      );
    } on DioException catch (e) {
      final respData = e.response?.data;
      final rawErr = respData is Map
          ? (respData['message'] ?? respData['error'] ?? e.message ?? '').toString()
          : (e.message ?? e.type.name);
      return ModEndorseResult.fromRawError(rawErr, targetEndorse: endorse);
    } catch (e) {
      return ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse);
    }
  }

  /// 获取指定 MOD 的所有可下载文件列表（自动过滤已删除/归档文件，主文件排前面）
  Future<List<ModFile>> fetchModFiles(int modId) async {
    final query = '''
    query FetchModFiles {
      modFiles(modId: $modId, gameId: $stardewGameId) {
        fileId
        name
        version
        category
        sizeInBytes
        date
        description
        primary
        uri
      }
    }
    ''';

    final data = await _postGraphql(query);
    final rawFiles = data['modFiles'] as List<dynamic>? ?? const [];
    final files = rawFiles
        .whereType<Map<String, dynamic>>()
        .map(ModFile.fromJson)
        .where((f) => !f.isHiddenCategory)
        .toList();

    // 按类别优先级（主文件 > 更新 > 可选 > 杂项 > 历史）及上传时间倒序排列
    int priority(String cat) {
      switch (cat.toUpperCase()) {
        case 'MAIN':
          return 0;
        case 'UPDATE':
          return 1;
        case 'OPTIONAL':
          return 2;
        case 'MISCELLANEOUS':
          return 3;
        case 'OLD_VERSION':
          return 4;
        default:
          return 5;
      }
    }

    files.sort((a, b) {
      final p = priority(a.category).compareTo(priority(b.category));
      if (p != 0) return p;
      return b.uploadedTimestamp.compareTo(a.uploadedTimestamp);
    });

    return files;
  }

  /// 校验 Nexus Mods API Key，自动获取真实用户名、头像并识别会员/免费身份
  Future<NexusUserProfile> validateApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw const NexusApiException('请输入有效的 Nexus Mods API Key。');
    }
    try {
      final resp = await _dio.get(
        'https://api.nexusmods.com/v1/users/validate.json',
        options: Options(headers: {'apikey': trimmed}),
      );
      final data = resp.data;
      if (data is! Map<String, dynamic>) {
        throw const NexusApiException('账号校验返回格式异常，请稍后重试。');
      }
      return NexusUserProfile(
        isLoggedIn: true,
        isWebLoggedIn: true,
        userId: int.tryParse(data['user_id']?.toString() ?? '') ?? 0,
        username: (data['name'] ?? 'Nexus 用户').toString(),
        avatarUrl: (data['profile_url'] ?? '').toString(),
        isPremium: data['is_premium'] == true,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        throw const NexusApiException('API Key 无效或已失效，请检查后重新输入。');
      }
      throw NexusApiException(_formatNetworkError(e));
    }
  }

  /// 拉取当前 N 网账号云端「Tracked Mods（关注收藏）」中的全部星露谷 MOD 编号（需已绑定 API Key）
  Future<List<int>> fetchTrackedStardewModIds() async {
    final apiKey = _currentSettings.nexusApiKey.trim();
    if (apiKey.isEmpty) {
      throw const NexusApiException('请先在「我的 → 登录 N 网」中绑定个人 API Key 后再同步 N 网云端关注。');
    }
    try {
      final resp = await _dio.get(
        'https://api.nexusmods.com/v1/user/tracked_mods.json',
        options: Options(
          headers: {'apikey': apiKey},
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final list = resp.data as List<dynamic>? ?? const [];
      final ids = <int>[];
      for (final item in list) {
        if (item is! Map) continue;
        if (item['domain_name']?.toString().toLowerCase() != stardewDomain) {
          continue;
        }
        final id = int.tryParse(item['mod_id']?.toString() ?? '');
        if (id != null && id > 0) ids.add(id);
      }
      return ids;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        throw const NexusApiException('API Key 无效或已过期，请重新验证登录。');
      }
      throw NexusApiException(_formatNetworkError(e));
    }
  }

  /// 免费账号已登录 Cookie 后台静默获取单文件下载直链（无需弹网页、无需滑屏点按钮）
  /// 若未登录或遇到 Cloudflare 真人验证则返回 null，交由调用方回退到网页确认。
  Future<String?> fetchFreeDirectDownloadUrl({
    required int modId,
    required int fileId,
    required String cookieHeader,
  }) async {
    if (cookieHeader.trim().isEmpty) return null;
    try {
      final resp = await _dio.post(
        'https://www.nexusmods.com/Core/Libs/Common/Managers/Downloads?GenerateDownloadUrl',
        data: 'fid=$fileId&game_id=$stardewGameId',
        options: Options(
          contentType: 'application/x-www-form-urlencoded; charset=UTF-8',
          headers: {
            'Cookie': cookieHeader,
            'Referer':
                'https://www.nexusmods.com/stardewvalley/mods/$modId?tab=files&file_id=$fileId',
            'Origin': 'https://www.nexusmods.com',
            'X-Requested-With': 'XMLHttpRequest',
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
          },
          receiveTimeout: const Duration(seconds: 12),
        ),
      );
      final data = resp.data;
      if (data is Map<String, dynamic>) {
        final url = data['url']?.toString() ?? '';
        if (url.startsWith('http')) return url;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Premium 会员专属：通过 v1 API 获取文件的极速直连下载地址
  Future<String> fetchPremiumDownloadUrl({
    required int modId,
    required int fileId,
  }) async {
    final apiKey = _currentSettings.nexusApiKey.trim();
    if (apiKey.isEmpty) {
      throw const NexusApiException('请先在「设置」中填写您的 Nexus Mods API Key。');
    }

    try {
      final resp = await _dio.get(
        'https://api.nexusmods.com/v1/games/$stardewDomain/mods/$modId/files/$fileId/download_link.json',
        options: Options(headers: {'apikey': apiKey}),
      );
      final list = resp.data as List<dynamic>?;
      if (list == null || list.isEmpty) {
        throw const NexusApiException('未能获取到直连下载地址，请稍后重试。');
      }
      final first = list.first as Map<String, dynamic>;
      final uri = first['URI']?.toString() ?? '';
      if (uri.isEmpty) {
        throw const NexusApiException('返回下载地址为空。');
      }
      return uri;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) {
        throw const NexusApiException(
          '当前 API Key 并非 Nexus Premium 会员账号，无法获取直链。\n建议在设置中切换为「免费账号模式」，或升级 N 网会员。',
        );
      }
      if (e.response?.statusCode == 401) {
        throw const NexusApiException('API Key 无效或已过期，请检查设置中的密钥。');
      }
      throw NexusApiException(_formatNetworkError(e));
    }
  }

  Future<Map<String, dynamic>> _postGraphql(String query) async {
    final cached = _queryCache[query];
    if (cached != null &&
        DateTime.now().difference(cached.ts).inMinutes < 5) {
      return cached.data;
    }

    // 跨境网络偶发抖动时自动静默重试 1 次
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _dio.post(
          _graphqlUrl,
          data: {'query': query},
          options: Options(headers: _authHeaders()),
        );
        final body = resp.data;
        if (body is! Map<String, dynamic>) {
          throw const NexusApiException('N 网返回数据格式异常，请稍后重试。');
        }
        if (body['errors'] != null && (body['errors'] as List).isNotEmpty) {
          final firstErr = (body['errors'] as List).first;
          final msg =
              (firstErr is Map ? firstErr['message'] : firstErr).toString();
          throw NexusApiException('N 网接口返回错误：$msg');
        }
        final result = (body['data'] as Map<String, dynamic>?) ?? const {};
        _queryCache[query] = (ts: DateTime.now(), data: result);
        return result;
      } on DioException catch (e) {
        final retryable = e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError;
        if (attempt == 0 && retryable) {
          await Future<void>.delayed(const Duration(milliseconds: 450));
          continue;
        }
        throw NexusApiException(_formatNetworkError(e));
      }
    }
    throw const NexusApiException('无法连接到 Nexus Mods 服务器，请检查网络或加速器状态。');
  }

  String _formatNetworkError(DioException e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return '无法连接到 Nexus Mods 服务器。\n请检查网络连接，或开启加速器/代理后重试（如代理未开全局模式，可在「设置」中填入本地代理端口）。';
    }
    if (e.response?.statusCode == 429) {
      return '请求过于频繁，已触发 N 网限流保护，请稍等片刻再试。';
    }
    return '网络请求失败（${e.response?.statusCode ?? e.type.name}），请确认加速器状态后重试。';
  }

  String _escapeGraphql(String input) {
    return input
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ');
  }
}

/// 友好的 N 网接口异常封装
class NexusApiException implements Exception {
  const NexusApiException(this.message);
  final String message;

  @override
  String toString() => message;
}
