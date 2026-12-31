import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/mod_models.dart';

/// SMAPI 官方兼容性列表服务（数据源自 Pathoschild/SmapiCompatibilityList）
/// 自动缓存到本地 24 小时，按 Nexus Mod ID 毫秒级查询 1.6 兼容状态。
class SmapiCompatService extends ChangeNotifier {
  static const _compatUrl =
      'https://raw.githubusercontent.com/Pathoschild/SmapiCompatibilityList/release/data/mods.jsonc';

  final Dio _dio;
  final Map<int, SmapiCompatibility> _compatMap = {};
  bool _loaded = false;
  bool _loading = false;

  SmapiCompatService(this._dio);

  bool get isLoaded => _loaded;
  int get totalEntries => _compatMap.length;

  /// 根据 Nexus Mod ID 查询兼容性信息
  SmapiCompatibility lookup(int nexusId) {
    return _compatMap[nexusId] ??
        SmapiCompatibility(
          nexusId: nexusId,
          status: SmapiCompatStatus.unknown,
          summary: SmapiCompatStatus.unknown.defaultHint,
        );
  }

  /// 初始化并加载兼容性数据库（优先读取 24 小时内本地缓存，否则后台拉取）
  Future<void> init({bool forceRefresh = false}) async {
    if (_loading) return;
    _loading = true;
    try {
      final cacheFile = await _getCacheFile();
      if (!forceRefresh && await cacheFile.exists()) {
        final stat = await cacheFile.stat();
        final age = DateTime.now().difference(stat.modified);
        if (age.inHours < 24) {
          final cachedText = await cacheFile.readAsString();
          _parseJsoncAndIndex(cachedText);
          _loaded = true;
          notifyListeners();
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
        _loaded = true;
        notifyListeners();
      }
    } catch (_) {
      // 网络失败时尝试降级使用旧缓存，不阻塞主流程
      try {
        final cacheFile = await _getCacheFile();
        if (await cacheFile.exists()) {
          _parseJsoncAndIndex(await cacheFile.readAsString());
          _loaded = true;
          notifyListeners();
        }
      } catch (_) {}
    } finally {
      _loading = false;
    }
  }

  Future<File> _getCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'smapi_compat_cache.jsonc'));
  }

  /// 清理本地缓存
  Future<void> clearCache() async {
    try {
      final f = await _getCacheFile();
      if (await f.exists()) await f.delete();
      _compatMap.clear();
      _loaded = false;
      notifyListeners();
    } catch (_) {}
  }

  /// 去除 JSONC 单行/多行注释与尾随逗号后解析并建立 Nexus ID 索引
  void _parseJsoncAndIndex(String jsonc) {
    final stripped = _stripJsoncComments(jsonc);
    final decoded = jsonDecode(stripped);
    if (decoded is! Map<String, dynamic>) return;
    final mods = decoded['mods'] as List<dynamic>? ?? const [];

    _compatMap.clear();
    for (final item in mods) {
      if (item is! Map<String, dynamic>) continue;
      final nexusRaw = item['nexus'];
      if (nexusRaw == null) continue;
      final nexusId = int.tryParse(nexusRaw.toString());
      if (nexusId == null) continue;

      final compat = item['compatibility'] as Map<String, dynamic>?;
      final statusStr = (compat?['status'] ?? 'ok').toString().toLowerCase();
      final summary = (compat?['summary'] ?? '').toString();
      final unofficialVersion = compat?['unofficialVersion']?.toString();
      final unofficialUrl = compat?['unofficialUrl']?.toString();

      final status = _mapStatus(statusStr);
      _compatMap[nexusId] = SmapiCompatibility(
        nexusId: nexusId,
        status: status,
        summary: summary.isNotEmpty ? summary : status.defaultHint,
        unofficialUrl: unofficialUrl,
        unofficialVersion: unofficialVersion,
      );
    }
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
          // 跳过单行注释
          i += 2;
          while (i < len && input[i] != '\n') {
            i++;
          }
        } else if (c == '/' && i + 1 < len && input[i + 1] == '*') {
          // 跳过多行注释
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
    // 清理对象或数组中的尾随逗号
    return buf.toString().replaceAll(RegExp(r',(\s*[}\]])'), r'$1');
  }
}
