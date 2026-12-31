import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'app_log_service.dart';

/// 零配置高可用中文翻译服务：
/// 1. 原生多 `q` 表单 POST 批量打包（把打开一个大型 MOD 的 80+ 次零散请求压缩为 2~4 次批量请求，彻底避免 429 限流）；
/// 2. 四级多引擎自动容灾降级：
///    - 线路 1：`clients5.google.com/translate_a/t?client=dict-chrome-ex`（支持多 `q` POST，极稳秒回）
///    - 线路 2：`translate.googleapis.com/translate_a/t?client=dict-chrome-ex`（同协议第二域名容灾）
///    - 线路 3：`translate.googleapis.com/translate_a/single?client=gtx`（传统接口兜底）
///    - 线路 4：`api.mymemory.translated.net/get`（完全独立于 Google 域名的第三方备用引擎）
/// 3. 并发门控（最多 3 路同时在飞）+ 技术词/布尔值（true/false、config.json、SMAPI）防乱翻保护 + 本地持久化缓存。
class TranslationService {
  static const int _maxConcurrentRequests = 3;
  static const int _maxBatchItems = 18;
  static const int _maxBatchChars = 3200;

  final Dio _dio;
  final Map<String, String> _cache = {};
  final Map<String, Future<String>> _inFlight = {};
  bool _dirty = false;

  // 轻量并发门控，防止极端情况下同时轰炸翻译接口触发风控
  int _activeRequests = 0;
  final List<Completer<void>> _waitQueue = [];

  // 线路健康冷却表：若某条线路刚触发 429/Sorry 拦截，短期冷却 90 秒优先走其他畅通线路
  final Map<String, DateTime> _endpointCooldownUntil = {};

  // 35ms 微批合并器：将 MOD 广场/本地模组同帧发出的大量零散 translateToZh 自动合并为单次多 q POST
  final Map<String, Completer<String>> _microBatchWaiters = {};
  Timer? _microBatchTimer;

  TranslationService(this._dio);

  /// 初始化并加载本地翻译缓存
  Future<void> init() async {
    try {
      final f = await _getCacheFile();
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            if (entry.value is String &&
                entry.value.toString().trim().isNotEmpty &&
                entry.value != entry.key) {
              _cache[entry.key] = entry.value as String;
            }
          }
        }
      }
    } catch (_) {}
  }

  /// 检测文本是否已经主要为中文（或纯链接/数字/符号无需翻译）
  bool isMostlyChinese(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return true;
    // 纯 URL 或无英文字母内容无需翻译
    if (!RegExp(r'[A-Za-z]{2,}').hasMatch(trimmed)) return true;
    if (RegExp(r'^\(?\s*https?://\S+\s*\)?$').hasMatch(trimmed)) return true;
    final cnMatches = RegExp(r'[\u4e00-\u9fa5]').allMatches(trimmed).length;
    return cnMatches >= 4 && cnMatches / trimmed.length > 0.25;
  }

  /// 获取已缓存的中文译文（同步，列表卡片零闪烁渲染）
  String? getCached(String source) {
    final key = source.trim();
    if (key.isEmpty) return '';
    return _cache[key];
  }

  /// 清理失败线路冷却（用户点击「重新翻译」时主动恢复全部线路探测）
  void resetCooldowns() {
    _endpointCooldownUntil.clear();
  }

  /// 将单条英文即时翻译为简体中文（支持长文分片 + 保护 true/false 与专有配置词）
  Future<String> translateToZh(String source, {bool forceRetry = false}) async {
    final trimmed = source.trim();
    if (trimmed.isEmpty || isMostlyChinese(trimmed)) return trimmed;

    if (!forceRetry) {
      final cached = _cache[trimmed];
      if (cached != null && cached.isNotEmpty) return cached;
    }

    final running = _inFlight[trimmed];
    if (running != null) return running;

    // 短文走 35ms 微批合并器，把广场 20 张卡片或本地 30 个模组的零散调用自动打包成 1~2 次请求
    if (trimmed.length <= 1000 && !forceRetry) {
      final existingWaiter = _microBatchWaiters[trimmed];
      if (existingWaiter != null) return existingWaiter.future;

      final waiter = Completer<String>();
      _microBatchWaiters[trimmed] = waiter;
      _inFlight[trimmed] = waiter.future;
      waiter.future.whenComplete(() => _inFlight.remove(trimmed));

      _microBatchTimer ??= Timer(
        const Duration(milliseconds: 35),
        _flushMicroBatch,
      );
      return waiter.future;
    }

    final future = _translateSingleWithProtection(trimmed);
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

  Future<void> _flushMicroBatch() async {
    _microBatchTimer = null;
    if (_microBatchWaiters.isEmpty) return;

    final snapshot = Map<String, Completer<String>>.from(_microBatchWaiters);
    _microBatchWaiters.clear();
    final keys = snapshot.keys.toList();

    try {
      final results = await translateBatchToZh(keys);
      for (int i = 0; i < keys.length; i++) {
        final key = keys[i];
        final tr = i < results.length && results[i].isNotEmpty
            ? results[i]
            : key;
        final c = snapshot[key];
        if (c != null && !c.isCompleted) c.complete(tr);
      }
    } catch (_) {
      for (final entry in snapshot.entries) {
        if (!entry.value.isCompleted) entry.value.complete(entry.key);
      }
    }
  }

  /// 高效批量翻译多条文本：
  /// 自动查缓存 -> 去重 -> 合并成极少数多 `q` 批量 POST 请求 -> 逐条还原受保护技术词。
  /// 打开大型 MOD（如 SVE 的 12 个文件 + 60 个段落）时，请求数从 100+ 骤降至 3~5 次，秒翻且不触发限流！
  Future<List<String>> translateBatchToZh(
    List<String> sources, {
    bool forceRetry = false,
  }) async {
    if (sources.isEmpty) return const [];

    final outputs = List<String>.filled(sources.length, '');
    final pendingBySource = <String, List<int>>{};

    for (int i = 0; i < sources.length; i++) {
      final trimmed = sources[i].trim();
      if (trimmed.isEmpty || isMostlyChinese(trimmed)) {
        outputs[i] = trimmed;
        continue;
      }
      if (!forceRetry) {
        final cached = _cache[trimmed];
        if (cached != null && cached.isNotEmpty) {
          outputs[i] = cached;
          continue;
        }
      }
      pendingBySource.putIfAbsent(trimmed, () => <int>[]).add(i);
    }

    if (pendingBySource.isEmpty) return outputs;

    // 区分超长文本（单独分片翻译）和常规文本（合并打包走原生多 q 批量翻译）
    final shortKeys = <String>[];
    final longKeys = <String>[];
    for (final key in pendingBySource.keys) {
      if (key.length > 1000) {
        longKeys.add(key);
      } else {
        shortKeys.add(key);
      }
    }

    // 1. 常规文本按数量与总字数打包成极少数批量请求
    if (shortKeys.isNotEmpty) {
      final protectedList = shortKeys.map(_protectTerms).toList();
      final batches = <List<int>>[];
      var currentBatch = <int>[];
      var currentChars = 0;

      for (int idx = 0; idx < protectedList.length; idx++) {
        final len = protectedList[idx].text.length;
        if (currentBatch.isNotEmpty &&
            (currentBatch.length >= _maxBatchItems ||
                currentChars + len > _maxBatchChars)) {
          batches.add(currentBatch);
          currentBatch = <int>[];
          currentChars = 0;
        }
        currentBatch.add(idx);
        currentChars += len;
      }
      if (currentBatch.isNotEmpty) batches.add(currentBatch);

      await Future.wait(
        batches.map((batchIndexes) async {
          final textsToSend =
              batchIndexes.map((idx) => protectedList[idx].text).toList();
          final translatedBatch = await _translateMultiWithFailover(
            textsToSend,
            sl: 'auto',
            tl: 'zh-CN',
          );
          for (int k = 0; k < batchIndexes.length; k++) {
            final idx = batchIndexes[k];
            final originalKey = shortKeys[idx];
            final restored = _restoreTerms(
              translatedBatch[k],
              protectedList[idx].tokens,
            ).trim();
            final finalText = restored.isNotEmpty ? restored : originalKey;
            if (finalText != originalKey) {
              _cache[originalKey] = finalText;
              _dirty = true;
            }
            for (final pos in pendingBySource[originalKey]!) {
              outputs[pos] = finalText;
            }
          }
        }),
      );
      if (_dirty) _scheduleSave();
    }

    // 2. 超长文本走分片批量翻译
    if (longKeys.isNotEmpty) {
      await Future.wait(
        longKeys.map((key) async {
          final translated = await translateToZh(key, forceRetry: forceRetry);
          for (final pos in pendingBySource[key]!) {
            outputs[pos] = translated;
          }
        }),
      );
    }

    return outputs;
  }

  /// 将中文搜索词转换为英文关键词，提升 N 网英文库搜索命中率
  Future<String> translateKeywordToEn(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !RegExp(r'[\u4e00-\u9fa5]').hasMatch(trimmed)) {
      return trimmed;
    }
    final cacheKey = 'en::$trimmed';
    if (_cache.containsKey(cacheKey)) return _cache[cacheKey]!;
    final resList = await _translateMultiWithFailover(
      [trimmed],
      sl: 'zh-CN',
      tl: 'en',
    );
    final res = resList.isNotEmpty ? resList.first.trim() : '';
    if (res.isNotEmpty && res != trimmed) {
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
    _endpointCooldownUntil.clear();
    try {
      final f = await _getCacheFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// 解析 Google `translate_a/t` 返回的 JSON（兼容 `sl=auto` 二维数组与 `sl=zh-CN` 一维数组）
  @visibleForTesting
  static List<String>? parseGoogleClientTResponse(
    dynamic data,
    int expectedCount,
  ) {
    if (data is String) {
      final t = data.trim();
      if (t.startsWith('<') || t.isEmpty) return null;
      try {
        data = jsonDecode(t);
      } catch (_) {
        return null;
      }
    }
    if (data is! List || data.isEmpty) return null;

    // 情况 1：单条且响应恰好是 [译文, 源语言]（当只传 1 个 q 时某些版本返回 2 元素字符串数组）
    if (expectedCount == 1 &&
        data.length == 2 &&
        data[0] is String &&
        data[1] is String &&
        (data[1] as String).length <= 10) {
      return [(data[0] as String)];
    }

    final result = <String>[];
    for (final item in data) {
      if (item is String) {
        result.add(item);
      } else if (item is List && item.isNotEmpty && item[0] is String) {
        result.add(item[0] as String);
      } else {
        return null;
      }
    }
    if (result.length != expectedCount) return null;
    return result;
  }

  /// 保护布尔值（true/false）、配置文件名（config.json）、URL 和星露谷核心缩写不被机翻破坏
  ({String text, Map<String, String> tokens}) _protectTerms(String text) {
    final tokens = <String, String>{};
    int idx = 0;

    final protectedText = text.replaceAllMapped(
      RegExp(
        r'(https?://[^\s\)\]]+|\b(?:true|false|null)\b|\b[A-Za-z0-9_\-]+\.(?:json|dll|xnb|zip|exe)\b|\b(?:SMAPI|Content Patcher|SpaceCore|GMCM|FTM|SVE|CP)\b)',
        caseSensitive: false,
      ),
      (m) {
        final placeholder = '@@K${idx++}@@';
        tokens[placeholder] = m.group(0)!;
        return placeholder;
      },
    );
    return (text: protectedText, tokens: tokens);
  }

  String _restoreTerms(String translated, Map<String, String> tokens) {
    var out = translated;
    for (final entry in tokens.entries) {
      out = out.replaceAll(entry.key, entry.value);
      out = out.replaceAll(
        entry.key.replaceAll('@@', ' @@ ').trim(),
        entry.value,
      );
      // 兼容少数引擎把 @@K0@@ 转成小写或带空格变体
      final numPart = entry.key.replaceAll(RegExp(r'[^0-9]'), '');
      out = out.replaceAll(
        RegExp('@+\\s*[kK]\\s*$numPart\\s*@+'),
        entry.value,
      );
    }
    return out;
  }

  Future<String> _translateSingleWithProtection(String text) async {
    final protected = _protectTerms(text);
    final chunks = _splitText(protected.text, maxLen: 1000);
    final translatedChunks = await _translateMultiWithFailover(
      chunks,
      sl: 'auto',
      tl: 'zh-CN',
    );
    return _restoreTerms(translatedChunks.join('\n'), protected.tokens);
  }

  bool _isEndpointCoolingDown(String id) {
    final until = _endpointCooldownUntil[id];
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _endpointCooldownUntil.remove(id);
      return false;
    }
    return true;
  }

  void _markEndpointCooldown(String id, String reason) {
    _endpointCooldownUntil[id] =
        DateTime.now().add(const Duration(seconds: 90));
    AppLogService.instance.warn('Translate', '线路 $id 暂时不可用（$reason），已自动切换备用线路');
  }

  /// 四级多引擎自动容灾批量翻译：任何一条线路被限流/超时/拦截都瞬间无感切下一条
  Future<List<String>> _translateMultiWithFailover(
    List<String> texts, {
    required String sl,
    required String tl,
  }) async {
    if (texts.isEmpty) return const [];

    // 线路 1：clients5.google.com/translate_a/t（支持原生多 q POST 批量，代理下最稳）
    if (!_isEndpointCoolingDown('clients5')) {
      final res = await _postGoogleClientT(
        endpointId: 'clients5',
        url: 'https://clients5.google.com/translate_a/t',
        texts: texts,
        sl: sl,
        tl: tl,
      );
      if (res != null) return res;
    }

    // 线路 2：translate.googleapis.com/translate_a/t（同协议第二域名容灾）
    if (!_isEndpointCoolingDown('gapi_t')) {
      final res = await _postGoogleClientT(
        endpointId: 'gapi_t',
        url: 'https://translate.googleapis.com/translate_a/t',
        texts: texts,
        sl: sl,
        tl: tl,
      );
      if (res != null) return res;
    }

    // 线路 3：translate.googleapis.com/translate_a/single（传统单条接口兜底）
    if (!_isEndpointCoolingDown('gapi_gtx')) {
      final singleResults = await _translateViaGoogleGtxFallback(
        texts: texts,
        sl: sl,
        tl: tl,
      );
      if (singleResults != null) return singleResults;
    }

    // 线路 4：MyMemory 公开翻译（完全独立于 Google 域名，断连 Google 时也能兜底翻出中文）
    if (!_isEndpointCoolingDown('mymemory')) {
      final mmResults = await _translateViaMyMemory(
        texts: texts,
        sl: sl,
        tl: tl,
      );
      if (mmResults != null) return mmResults;
    }

    // 全部线路均失败时，按原样返回（外层检测到未变化不会写入缓存，方便用户稍后点「重新翻译」）
    return List<String>.from(texts);
  }

  /// 通过 `POST /translate_a/t?client=dict-chrome-ex` 原生批量发送多条 `q=` 参数
  Future<List<String>?> _postGoogleClientT({
    required String endpointId,
    required String url,
    required List<String> texts,
    required String sl,
    required String tl,
  }) async {
    return _withConcurrencySlot(() async {
      try {
        final encodedBody = texts
            .map((t) => 'q=${Uri.encodeQueryComponent(t)}')
            .join('&');
        final resp = await _dio.post(
          url,
          queryParameters: {
            'client': 'dict-chrome-ex',
            'sl': sl,
            'tl': tl,
          },
          data: encodedBody,
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            receiveTimeout: const Duration(seconds: 12),
            sendTimeout: const Duration(seconds: 10),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              'Accept': 'application/json, text/plain, */*',
            },
          ),
        );
        final parsed = parseGoogleClientTResponse(resp.data, texts.length);
        if (parsed != null) return parsed;
        _markEndpointCooldown(endpointId, '返回格式异常或被风控页拦截');
        return null;
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 429 || code == 403) {
          _markEndpointCooldown(endpointId, 'HTTP $code');
        }
        return null;
      } catch (_) {
        return null;
      }
    });
  }

  /// 线路 3 兜底：使用分隔符打包调用 `translate_a/single?client=gtx`
  Future<List<String>?> _translateViaGoogleGtxFallback({
    required List<String> texts,
    required String sl,
    required String tl,
  }) async {
    return _withConcurrencySlot(() async {
      try {
        const sep = '\n[[[SNW_SEP]]]\n';
        final joined = texts.join(sep);
        final resp = await _dio.post(
          'https://translate.googleapis.com/translate_a/single',
          queryParameters: {
            'client': 'gtx',
            'sl': sl,
            'tl': tl,
            'dt': 't',
          },
          data: 'q=${Uri.encodeQueryComponent(joined)}',
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            receiveTimeout: const Duration(seconds: 10),
            headers: const {'User-Agent': 'Mozilla/5.0'},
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
          final merged = sb.toString();
          if (texts.length == 1) return [merged];
          final parts = merged
              .split(RegExp(r'\s*\[\[\[\s*SNW_SEP\s*\]\]\]\s*'))
              .map((s) => s.trim())
              .toList();
          if (parts.length == texts.length) return parts;
        }
        _markEndpointCooldown('gapi_gtx', '被风控拦截或响应异常');
        return null;
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 429 || code == 403) {
          _markEndpointCooldown('gapi_gtx', 'HTTP $code');
        }
        return null;
      } catch (_) {
        return null;
      }
    });
  }

  /// 线路 4 兜底：MyMemory 公开翻译接口（单条不超过 480 字，独立于 Google 域名）
  Future<List<String>?> _translateViaMyMemory({
    required List<String> texts,
    required String sl,
    required String tl,
  }) async {
    final srcLang = sl == 'auto' ? 'en' : sl;
    final langpair = '$srcLang|$tl';
    final results = <String>[];
    bool anySuccess = false;

    for (final item in texts) {
      if (item.length > 480) {
        // MyMemory 单请求上限 500 字节，长文本拆段翻译
        final subChunks = _splitText(item, maxLen: 420);
        final subOut = <String>[];
        for (final sub in subChunks) {
          final tr = await _fetchSingleMyMemory(sub, langpair: langpair);
          if (tr != null) {
            anySuccess = true;
            subOut.add(tr);
          } else {
            subOut.add(sub);
          }
        }
        results.add(subOut.join('\n'));
      } else {
        final tr = await _fetchSingleMyMemory(item, langpair: langpair);
        if (tr != null) {
          anySuccess = true;
          results.add(tr);
        } else {
          results.add(item);
        }
      }
    }

    if (!anySuccess) {
      _markEndpointCooldown('mymemory', '请求超时或配额已满');
      return null;
    }
    return results;
  }

  Future<String?> _fetchSingleMyMemory(
    String text, {
    required String langpair,
  }) async {
    return _withConcurrencySlot(() async {
      try {
        final resp = await _dio.get(
          'https://api.mymemory.translated.net/get',
          queryParameters: {'q': text, 'langpair': langpair},
          options: Options(
            receiveTimeout: const Duration(seconds: 8),
            headers: const {'User-Agent': 'StardewNW/1.8'},
          ),
        );
        final data = resp.data is String ? jsonDecode(resp.data) : resp.data;
        if (data is Map<String, dynamic>) {
          if (data['quotaFinished'] == true) return null;
          final rd = data['responseData'];
          if (rd is Map<String, dynamic>) {
            final translated = (rd['translatedText'] ?? '').toString().trim();
            if (translated.isNotEmpty &&
                !translated.toUpperCase().contains('MYMEMORY WARNING')) {
              return translated;
            }
          }
        }
        return null;
      } catch (_) {
        return null;
      }
    });
  }

  Future<T> _withConcurrencySlot<T>(Future<T> Function() action) async {
    if (_activeRequests >= _maxConcurrentRequests) {
      final waiter = Completer<void>();
      _waitQueue.add(waiter);
      await waiter.future;
    }
    _activeRequests++;
    try {
      return await action();
    } finally {
      _activeRequests--;
      if (_waitQueue.isNotEmpty) {
        _waitQueue.removeAt(0).complete();
      }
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
        if (_cache.length > 4000) {
          final keysToRemove = _cache.keys.take(_cache.length - 3500).toList();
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
