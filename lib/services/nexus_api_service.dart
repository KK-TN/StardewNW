import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import '../models/mod_models.dart';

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

  /// 根据用户设置同步更新代理和 API Key 配置
  void applySettings(AppSettings settings) {
    _currentSettings = settings;
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        if (settings.useCustomProxy &&
            settings.proxyHost.isNotEmpty &&
            settings.proxyPort.isNotEmpty) {
          final proxy = '${settings.proxyHost}:${settings.proxyPort}';
          client.findProxy = (uri) => 'PROXY $proxy; DIRECT';
        }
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
          modCategory {
            id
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
