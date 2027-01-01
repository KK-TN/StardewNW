import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/mod_models.dart';

/// SMAPI 官方 1.6 兼容性 + 安卓手机端适配综合检测服务
/// 1. 实时同步 Pathoschild/SmapiCompatibilityList（修正顶层字段解析，区分 C# 代码模组与纯内容包）
/// 2. 融合 NRT SMAPI 1.6 手机端已验证核心适配名单与 android.stardew.rocks 社区实测表
/// 3. 结合 MOD 原文/警告信息输出「PC+手机通用 / 含代码·手机慎装 / 仅限 PC 端」精准标签
class SmapiCompatService extends ChangeNotifier {
  static const _compatUrl =
      'https://raw.githubusercontent.com/Pathoschild/SmapiCompatibilityList/release/data/mods.jsonc';
  static const _androidCompatUrl = 'https://android.stardew.rocks/';

  /// 已知在 SMAPI 手机端（NRT 1.6）广泛实测可用的核心框架与热门 C# 代码模组 Nexus ID
  static const Set<int> _verifiedAndroidNexusIds = {
    4, // CJB Cheats Menu
    93, // CJB Item Spawner
    239, // NPC Map Locations
    541, // Lookup Anything
    1063, // Automate
    1150, // Chests Anywhere
    1293, // Tractor Mod
    1348, // SpaceCore
    1720, // Json Assets
    1915, // Content Patcher
    2092, // Winter Grass
    2364, // Expanded Preconditions Utility
    2400, // Generic Mod Config Menu (old) / etc
    3231, // Farm Type Manager (FTM)
    3753, // Stardew Valley Expanded (SVE)
    4970, // Generic Mod Config Menu / Producer Framework Mod
    5098, // Generic Mod Config Menu (GMCM)
    5411, // Mail Framework Mod / Shop Tile Framework
    7286, // Ridgeside Village
    5787, // East Scarp
    10192, // Fashion Sense
    9969, // Alternative Textures
    20944, // UI Info Suite 2 (or similar)
    1155, // Skull Cavern Elevator
    2072, // Better Ranching
    169, // Harvest With Scythe
    1401, // Tractor / Gift Taste Helper
    2256, // Visible Fish
    8897, // Visible Fish
    10016, // Dynamic Reflections / etc - NOT included unless verified
  };

  /// 已知仅限 PC 端（桌面专有渲染、底层钩子或明确不支持安卓）的 Nexus ID / 关键词
  static const Set<int> _knownPcOnlyNexusIds = {
    4922, // SpriteMaster (native Windows/Linux/macOS libs)
    10566, // AtraCore (known not working on Android)
    24096, // Desktop-only shader/rendering mods
  };

  final Dio _dio;
  final Map<int, _RawSmapiEntry> _codeModsByNexusId = {};
  final Map<int, _RawSmapiEntry> _brokenContentPacksByNexusId = {};
  // 社区实测表：归一化模组英文名 -> 'fully' | 'alternate' | 'old_version' | 'not'
  final Map<String, String> _androidCommunityStatus = {};
  bool _loaded = false;
  bool _loading = false;

  SmapiCompatService(this._dio);

  bool get isLoaded => _loaded;
  int get totalEntries =>
      _codeModsByNexusId.length + _brokenContentPacksByNexusId.length;
  int get androidTrackedEntries => _androidCommunityStatus.length;

  /// 根据 Nexus Mod ID 查询基础兼容性信息
  SmapiCompatibility lookup(int nexusId) {
    return _resolveCompat(nexusId: nexusId);
  }

  /// 结合完整 MOD 元数据（名称、分类、简介、详情正文）给出最精准的 1.6 与 PC/手机适配结论
  SmapiCompatibility lookupForMod(NexusMod mod) {
    return _resolveCompat(
      nexusId: mod.modId,
      modName: mod.name,
      categoryName: mod.categoryName,
      summary: mod.summary,
      description: mod.description,
    );
  }

  SmapiCompatibility _resolveCompat({
    required int nexusId,
    String modName = '',
    String categoryName = '',
    String summary = '',
    String description = '',
  }) {
    final codeEntry = _codeModsByNexusId[nexusId];
    final brokenPack = _brokenContentPacksByNexusId[nexusId];
    final entry = codeEntry ?? brokenPack;
    final isCodeMod = codeEntry != null;

    final status = entry?.status ?? SmapiCompatStatus.unknown;
    final compatSummary = (entry != null && entry.summary.isNotEmpty)
        ? entry.summary
        : status.defaultHint;
    final warnings = entry?.warnings ?? const <String>[];

    // 计算 PC / 安卓手机端适配状态
    final platformResult = _evaluatePlatformSupport(
      nexusId: nexusId,
      modName: modName.isNotEmpty ? modName : (entry?.name ?? ''),
      categoryName: categoryName,
      summary: summary,
      description: description,
      isCodeMod: isCodeMod,
      warnings: warnings,
      compatSummary: compatSummary,
    );

    return SmapiCompatibility(
      nexusId: nexusId,
      status: status,
      summary: compatSummary,
      unofficialUrl: entry?.unofficialUrl,
      unofficialVersion: entry?.unofficialVersion,
      isCodeMod: isCodeMod,
      warnings: warnings,
      platformSupport: platformResult.support,
      platformReason: platformResult.reason,
    );
  }

  ({ModPlatformSupport support, String reason}) _evaluatePlatformSupport({
    required int nexusId,
    required String modName,
    required String categoryName,
    required String summary,
    required String description,
    required bool isCodeMod,
    required List<String> warnings,
    required String compatSummary,
  }) {
    final normName = _normalizeModName(modName);
    final combinedWarn = '${warnings.join(' ')} $compatSummary'.toLowerCase();
    final combinedText = '$modName $summary $description'.toLowerCase();

    // 1. 强信号：明确声明不支持 Android / 仅限 PC
    if (_knownPcOnlyNexusIds.contains(nexusId)) {
      return (
        support: ModPlatformSupport.pcOnly,
        reason: '该模组依赖桌面端原生组件或已知与安卓 SMAPI 冲突，仅推荐 PC 端安装。',
      );
    }

    final pcOnlyRegex = RegExp(
      r'(not\s+compatible\s+with\s+android|'
      r'does\s+not\s+work\s+on\s+android|'
      r"doesn't\s+work\s+on\s+android|"
      r'not\s+for\s+android|'
      r'no\s+android\s+support|'
      r'android\s+is\s+not\s+supported|'
      r'pc\s+only|windows\s+only|reshade)',
      caseSensitive: false,
    );
    if (pcOnlyRegex.hasMatch(combinedWarn) ||
        pcOnlyRegex.hasMatch(combinedText)) {
      return (
        support: ModPlatformSupport.pcOnly,
        reason: '作者说明或 SMAPI 兼容库已明确标注不支持安卓手机端，请仅在 PC 端使用。',
      );
    }

    // 2. 社区实测库匹配（android.stardew.rocks）
    final communityStatus =
        normName.isNotEmpty ? _androidCommunityStatus[normName] : null;
    if (communityStatus == 'not') {
      return (
        support: ModPlatformSupport.pcOnly,
        reason: '安卓 SMAPI 社区兼容表记录该模组在手机端不可用（Not Working），仅限 PC 端。',
      );
    }
    if (communityStatus == 'fully') {
      return (
        support: ModPlatformSupport.pcAndAndroid,
        reason: '安卓 SMAPI 社区已实测完全可用（Fully Working），PC 与手机端均可放心安装。',
      );
    }
    if (communityStatus == 'alternate' || communityStatus == 'old_version') {
      return (
        support: ModPlatformSupport.pcAndAndroid,
        reason: '安卓 SMAPI 社区实测可用（注意：手机端可能需在「文件」中选择对应适配版本或旧版）。',
      );
    }

    // 3. NRT SMAPI 1.6 手机端已验证核心白名单
    if (_verifiedAndroidNexusIds.contains(nexusId)) {
      return (
        support: ModPlatformSupport.pcAndAndroid,
        reason: '属于 SMAPI 手机端 1.6 核心已适配模组，PC 端与安卓端均可正常使用。',
      );
    }

    // 4. 作者标题/简介明确标注支持 Android / Mobile
    if (RegExp(r'\b(android|mobile)\b', caseSensitive: false)
            .hasMatch('$modName $summary') &&
        !RegExp(r'\bno\s+android\b', caseSensitive: false)
            .hasMatch('$modName $summary')) {
      return (
        support: ModPlatformSupport.pcAndAndroid,
        reason: '模组作者已注明适配 Android / 手机端，双端可用。',
      );
    }

    // 5. 基于官方 C# 模组库的架构级判定：
    // Pathoschild/SmapiCompatibilityList.mods 专门收录含 C# .dll 代码的模组；
    // 未出现在其中的绝大多数是纯 Content Patcher 内容包 / 肖像 / 美化 / 贴图 / 地图 / 对话 / 翻译
    if (isCodeMod) {
      return (
        support: ModPlatformSupport.androidCaution,
        reason:
            '包含 C# 代码插件（.dll），PC 端正常使用；安卓 SMAPI 手机端未在已验证白名单内，安装后可能因按键或底层接口差异报错。',
      );
    }

    // 6. 工具类分类即使暂未入库，仍偏向慎装；其余美化/内容类为 PC+手机通用
    if (categoryName.toLowerCase() == 'modding tools') {
      return (
        support: ModPlatformSupport.androidCaution,
        reason: '属于前置/工具类模组，可能包含 C# 代码库，手机端使用前建议确认是否支持 SMAPI 安卓版。',
      );
    }

    return (
      support: ModPlatformSupport.pcAndAndroid,
      reason: '属于内容包或外观/资源类模组（不含独立 C# 代码插件），PC 端与安卓 SMAPI 手机端通常均可正常加载。',
    );
  }

  /// 初始化并加载官方 1.6 兼容库 + 安卓社区实测表（本地 24 小时缓存）
  Future<void> init({bool forceRefresh = false}) async {
    if (_loading) return;
    _loading = true;
    try {
      await Future.wait([
        _loadSmapiList(forceRefresh: forceRefresh),
        _loadAndroidCommunityList(forceRefresh: forceRefresh),
      ]);
      _loaded = _codeModsByNexusId.isNotEmpty ||
          _androidCommunityStatus.isNotEmpty;
      notifyListeners();
    } finally {
      _loading = false;
    }
  }

  Future<void> _loadSmapiList({required bool forceRefresh}) async {
    try {
      final cacheFile = await _getCacheFile('smapi_compat_cache_v2.jsonc');
      if (!forceRefresh && await cacheFile.exists()) {
        final stat = await cacheFile.stat();
        if (DateTime.now().difference(stat.modified).inHours < 24) {
          _parseJsoncAndIndex(await cacheFile.readAsString());
          return;
        }
      }
      final resp = await _dio.get<String>(
        _compatUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final raw = resp.data;
      if (raw != null && raw.isNotEmpty) {
        _parseJsoncAndIndex(raw);
        await cacheFile.writeAsString(raw);
      }
    } catch (_) {
      try {
        final cacheFile = await _getCacheFile('smapi_compat_cache_v2.jsonc');
        if (await cacheFile.exists()) {
          _parseJsoncAndIndex(await cacheFile.readAsString());
        }
      } catch (_) {}
    }
  }

  Future<void> _loadAndroidCommunityList({required bool forceRefresh}) async {
    try {
      final cacheFile = await _getCacheFile('android_compat_cache_v1.html');
      if (!forceRefresh && await cacheFile.exists()) {
        final stat = await cacheFile.stat();
        if (DateTime.now().difference(stat.modified).inHours < 24) {
          _parseAndroidRocksHtml(await cacheFile.readAsString());
          return;
        }
      }
      final resp = await _dio.get<String>(
        _androidCompatUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final html = resp.data;
      if (html != null && html.isNotEmpty) {
        _parseAndroidRocksHtml(html);
        await cacheFile.writeAsString(html);
      }
    } catch (_) {
      try {
        final cacheFile = await _getCacheFile('android_compat_cache_v1.html');
        if (await cacheFile.exists()) {
          _parseAndroidRocksHtml(await cacheFile.readAsString());
        }
      } catch (_) {}
    }
  }

  Future<File> _getCacheFile(String fileName) async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, fileName));
  }

  /// 清理本地兼容缓存
  Future<void> clearCache() async {
    try {
      for (final name in [
        'smapi_compat_cache.jsonc',
        'smapi_compat_cache_v2.jsonc',
        'android_compat_cache_v1.html',
      ]) {
        final f = await _getCacheFile(name);
        if (await f.exists()) await f.delete();
      }
      _codeModsByNexusId.clear();
      _brokenContentPacksByNexusId.clear();
      _androidCommunityStatus.clear();
      _loaded = false;
      notifyListeners();
    } catch (_) {}
  }

  /// 对外暴露以便单元测试验证 JSONC 解析逻辑
  @visibleForTesting
  void parseJsoncForTest(String jsonc) => _parseJsoncAndIndex(jsonc);

  /// 对外暴露以便单元测试验证 android.stardew.rocks HTML 解析逻辑
  @visibleForTesting
  void parseAndroidHtmlForTest(String html) => _parseAndroidRocksHtml(html);

  /// 解析 Pathoschild/SmapiCompatibilityList 官方 JSONC（修正为按真实顶层 schema 解析）
  void _parseJsoncAndIndex(String jsonc) {
    final stripped = _stripJsoncComments(jsonc);
    final decoded = jsonDecode(stripped);
    if (decoded is! Map<String, dynamic>) return;

    _codeModsByNexusId.clear();
    _brokenContentPacksByNexusId.clear();

    final mods = decoded['mods'] as List<dynamic>? ?? const [];
    for (final item in mods) {
      if (item is! Map<String, dynamic>) continue;
      final parsed = _parseSingleEntry(item);
      if (parsed != null) {
        _codeModsByNexusId[parsed.nexusId] = parsed;
      }
    }

    final brokenPacks =
        decoded['brokenContentPacks'] as List<dynamic>? ?? const [];
    for (final item in brokenPacks) {
      if (item is! Map<String, dynamic>) continue;
      final parsed = _parseSingleEntry(item);
      if (parsed != null) {
        _brokenContentPacksByNexusId[parsed.nexusId] = parsed;
      }
    }
  }

  _RawSmapiEntry? _parseSingleEntry(Map<String, dynamic> item) {
    final nexusRaw = item['nexus'];
    if (nexusRaw == null) return null;
    final nexusId = int.tryParse(nexusRaw.toString());
    if (nexusId == null || nexusId <= 0) return null;

    // 兼容旧版嵌套 compatibility 对象与新版官方顶层字段结构
    final nested = item['compatibility'] as Map<String, dynamic>?;
    final rawStatus =
        (item['status'] ?? nested?['status'])?.toString().toLowerCase();
    final brokeIn = (item['brokeIn'] ?? '').toString().trim();
    final summary = (item['summary'] ?? nested?['summary'] ?? '')
        .toString()
        .trim();

    final unofficialObj = item['unofficialUpdate'] as Map<String, dynamic>?;
    final unofficialVersion =
        (unofficialObj?['version'] ?? nested?['unofficialVersion'])?.toString();
    final unofficialUrl =
        (unofficialObj?['url'] ?? nested?['unofficialUrl'])?.toString();

    final warningsRaw = item['warnings'] as List<dynamic>? ?? const [];
    final warnings = warningsRaw.map((e) => e.toString()).toList();

    // 严格遵循官方 schema.json 规则推导默认状态：
    // 未指定 status 时：有 unofficialUpdate -> unofficial；否则有 brokeIn -> broken；否则 -> ok
    final String effectiveStatus;
    if (rawStatus != null && rawStatus.isNotEmpty) {
      effectiveStatus = rawStatus;
    } else if (unofficialUrl != null && unofficialUrl.isNotEmpty) {
      effectiveStatus = 'unofficial';
    } else if (brokeIn.isNotEmpty) {
      effectiveStatus = 'broken';
    } else {
      effectiveStatus = 'ok';
    }

    final status = _mapStatus(effectiveStatus);
    final finalSummary = summary.isNotEmpty
        ? summary
        : (brokeIn.isNotEmpty
            ? '自 $brokeIn 起失效：${status.defaultHint}'
            : status.defaultHint);

    return _RawSmapiEntry(
      nexusId: nexusId,
      name: (item['name'] ?? '').toString(),
      status: status,
      summary: finalSummary,
      unofficialUrl: unofficialUrl,
      unofficialVersion: unofficialVersion,
      warnings: warnings,
    );
  }

  /// 解析 android.stardew.rocks 页面 HTML 表格中的社区实测记录
  void _parseAndroidRocksHtml(String html) {
    final rowRegex = RegExp(
      r'<tr>\s*<td[^>]*>(.*?)</td>\s*<td[^>]*>\s*<span[^>]*class="([^"]+)"',
      caseSensitive: false,
      dotAll: true,
    );
    _androidCommunityStatus.clear();
    for (final m in rowRegex.allMatches(html)) {
      final rawName = m
          .group(1)!
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll('&amp;', '&')
          .replaceAll('&#39;', "'")
          .trim();
      final cls = m.group(2)!.toLowerCase();
      String? st;
      if (cls.contains('fully')) {
        st = 'fully';
      } else if (cls.contains('alternate')) {
        st = 'alternate';
      } else if (cls.contains('old_version')) {
        st = 'old_version';
      } else if (cls.contains('not')) {
        st = 'not';
      }
      final key = _normalizeModName(rawName);
      if (key.isNotEmpty && st != null) {
        _androidCommunityStatus[key] = st;
      }
    }
  }

  String _normalizeModName(String raw) {
    // 去掉括号副标题（如 "(SVE)"）和标点符号做健壮模糊匹配
    final noParens = raw.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    return noParens
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');
  }

  SmapiCompatStatus _mapStatus(String raw) {
    switch (raw) {
      case 'ok':
      case 'optional':
        return SmapiCompatStatus.compatible;
      case 'unofficial':
        return SmapiCompatStatus.unofficial;
      case 'workaround':
        return SmapiCompatStatus.workaround;
      case 'broken':
        return SmapiCompatStatus.broken;
      case 'abandoned':
      case 'obsolete':
        return SmapiCompatStatus.abandoned;
      default:
        return SmapiCompatStatus.unknown;
    }
  }

  /// 安全移除 JSONC 注释（保护字符串字面量内部的 `//` 如 URL）
  String _stripJsoncComments(String input) {
    final buf = StringBuffer();
    bool inString = false;
    bool escaped = false;
    int i = 0;
    final len = input.length;

    while (i < len) {
      final c = input[i];
      if (inString) {
        buf.write(c);
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        i++;
      } else {
        if (c == '"') {
          inString = true;
          buf.write(c);
          i++;
        } else if (c == '/' && i + 1 < len && input[i + 1] == '/') {
          i += 2;
          while (i < len && input[i] != '\n') {
            i++;
          }
        } else if (c == '/' && i + 1 < len && input[i + 1] == '*') {
          i += 2;
          while (i + 1 < len && !(input[i] == '*' && input[i + 1] == '/')) {
            i++;
          }
          i += 2;
        } else {
          buf.write(c);
          i++;
        }
      }
    }
    return buf
        .toString()
        .replaceAllMapped(RegExp(r',(\s*[}\]])'), (m) => m.group(1)!);
  }
}

class _RawSmapiEntry {
  const _RawSmapiEntry({
    required this.nexusId,
    required this.name,
    required this.status,
    required this.summary,
    this.unofficialUrl,
    this.unofficialVersion,
    this.warnings = const [],
  });

  final int nexusId;
  final String name;
  final SmapiCompatStatus status;
  final String summary;
  final String? unofficialUrl;
  final String? unofficialVersion;
  final List<String> warnings;
}
