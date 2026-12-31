import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 零配置即时中文翻译服务（并发提速 + 技术词/布尔值防乱翻保护 + 本地持久化缓存）
class TranslationService {
  final Dio _dio;
  final Map<String, String> _cache = {};
  final Map<String, Future<String>> _inFlight = {};
  bool _dirty = false;

  TranslationService(this._dio);

  /// 初始化并加载本地翻译缓存
  Future<void> init() async {
    try {
      final f = await _getCacheFile();
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            if (entry.value is String) {
              _cache[entry.key] = entry.value as String;
            }
          }
        }
      }
    } catch (_) {}
  }

  /// 检测文本是否已经主要为中文
  bool isMostlyChinese(String text) {
    if (text.trim().isEmpty) return true;
    final cnMatches = RegExp(r'[\u4e00-\u9fa5]').allMatches(text).length;
    return cnMatches >= 4 && cnMatches / text.length > 0.25;
  }

  /// 获取已缓存的中文译文（同步，列表卡片零闪烁渲染）
  String? getCached(String source) {
    final key = source.trim();
    if (key.isEmpty) return '';
    return _cache[key];
  }

  /// 将英文即时翻译为简体中文（支持长文并发分片 + 保护 true/false 与专有配置词）
  Future<String> translateToZh(String source) async {
    final trimmed = source.trim();
    if (trimmed.isEmpty || isMostlyChinese(trimmed)) return trimmed;

    final cached = _cache[trimmed];
    if (cached != null && cached.isNotEmpty) return cached;

    final running = _inFlight[trimmed];
    if (running != null) return running;

    final future = _translateWithProtection(trimmed);
    _inFlight[trimmed] = future;
    try {
      final result = await future;
      if (result.isNotEmpty && result != trimmed) {
        _cache[trimmed] = result;
        _dirty = true;
        _scheduleSave();
      }
      return result;
    } finally {
      _inFlight.remove(trimmed);
    }
  }

  /// 并发批量翻译多条文本（供文件列表、章节块提速使用）
  Future<List<String>> translateBatchToZh(List<String> sources) async {
    if (sources.isEmpty) return const [];
    return Future.wait(sources.map(translateToZh));
  }

  /// 将中文搜索词转换为英文关键词，提升 N 网英文库搜索命中率
  Future<String> translateKeywordToEn(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !RegExp(r'[\u4e00-\u9fa5]').hasMatch(trimmed)) {
      return trimmed;
    }
    final cacheKey = 'en::$trimmed';
    if (_cache.containsKey(cacheKey)) return _cache[cacheKey]!;
    final res = await _doTranslateConcurrent(trimmed, sl: 'zh-CN', tl: 'en');
    if (res.isNotEmpty) {
      _cache[cacheKey] = res;
      _dirty = true;
      _scheduleSave();
      return res;
    }
    return trimmed;
  }

  /// 清理全部本地翻译缓存
  Future<void> clearCache() async {
    _cache.clear();
    try {
      final f = await _getCacheFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// 保护布尔值（true/false）、配置文件名（config.json/manifest.json）和星露谷框架名不被机翻破坏
  Future<String> _translateWithProtection(String text) async {
    final tokens = <String, String>{};
    int idx = 0;

    final protectedText = text.replaceAllMapped(
      RegExp(
        r'(\b(?:true|false|null)\b|\b[A-Za-z0-9_\-]+\.(?:json|dll|xnb|zip|exe)\b|\b(?:SMAPI|Content Patcher|SpaceCore|GMCM|FTM|CP)\b)',
        caseSensitive: false,
      ),
      (m) {
        final placeholder = '@@K${idx++}@@';
        tokens[placeholder] = m.group(0)!;
        return placeholder;
      },
    );

    var translated =
        await _doTranslateConcurrent(protectedText, sl: 'auto', tl: 'zh-CN');

    // 还原受保护的技术词与 true/false
    for (final entry in tokens.entries) {
      translated = translated.replaceAll(entry.key, entry.value);
      // 兼容翻译引擎在占位符两侧偶发加空格的情况
      translated = translated.replaceAll(
        entry.key.replaceAll('@@', ' @@ ').trim(),
        entry.value,
      );
    }
    return translated;
  }

  /// 并发分片翻译（每片 1200 字，多片并行发出，速度比串行快 3~5 倍）
  Future<String> _doTranslateConcurrent(
    String text, {
    required String sl,
    required String tl,
  }) async {
    final chunks = _splitText(text, maxLen: 1200);
    if (chunks.length == 1) {
      return _translateSingleChunk(chunks.first, sl: sl, tl: tl);
    }
    final results = await Future.wait(
      chunks.map((c) => _translateSingleChunk(c, sl: sl, tl: tl)),
    );
    return results.join('\n');
  }

  Future<String> _translateSingleChunk(
    String chunk, {
    required String sl,
    required String tl,
  }) async {
    try {
      final resp = await _dio.get(
        'https://translate.googleapis.com/translate_a/single',
        queryParameters: {
          'client': 'gtx',
          'sl': sl,
          'tl': tl,
          'dt': 't',
          'q': chunk,
        },
        options: Options(
          receiveTimeout: const Duration(seconds: 10),
          headers: {'User-Agent': 'Mozilla/5.0'},
        ),
      );
      final data = resp.data;
      if (data is List && data.isNotEmpty && data[0] is List) {
        final sb = StringBuffer();
        for (final seg in data[0] as List) {
          if (seg is List && seg.isNotEmpty && seg[0] != null) {
            sb.write(seg[0].toString());
          }
        }
        return sb.toString();
      }
      return chunk;
    } catch (_) {
      return chunk;
    }
  }

  List<String> _splitText(String text, {required int maxLen}) {
    if (text.length <= maxLen) return [text];
    final result = <String>[];
    final paragraphs = text.split('\n');
    final current = StringBuffer();

    for (final para in paragraphs) {
      if (current.length + para.length + 1 > maxLen && current.isNotEmpty) {
        result.add(current.toString());
        current.clear();
      }
      if (para.length > maxLen) {
        for (int i = 0; i < para.length; i += maxLen) {
          final end = (i + maxLen < para.length) ? i + maxLen : para.length;
          result.add(para.substring(i, end));
        }
      } else {
        if (current.isNotEmpty) current.write('\n');
        current.write(para);
      }
    }
    if (current.isNotEmpty) result.add(current.toString());
    return result;
  }

  bool _saving = false;
  Future<void> _scheduleSave() async {
    if (_saving || !_dirty) return;
    _saving = true;
    await Future<void>.delayed(const Duration(seconds: 2));
    try {
      if (_dirty) {
        _dirty = false;
        if (_cache.length > 3000) {
          final keysToRemove = _cache.keys.take(_cache.length - 2500).toList();
          for (final k in keysToRemove) {
            _cache.remove(k);
          }
        }
        final f = await _getCacheFile();
        await f.writeAsString(jsonEncode(_cache));
      }
    } catch (_) {
    } finally {
      _saving = false;
    }
  }

  Future<File> _getCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'translation_cache_v1.json'));
  }
}
