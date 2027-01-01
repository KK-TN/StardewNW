import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'android_storage_service.dart';
import 'translation_service.dart';

/// 本地 MOD 游戏内中文化与 i18n 自动机翻引擎（Android Shizuku 与 Windows 本地目录双端共用）：
/// 1. 方案 A（GMCM 游戏内列表名汉化）：
///    - 严格只修改 manifest.json 顶层的 `"Name"` 字段为 `"中文译名 (英文原名)"`；
///    - 绝不触碰 UniqueID / Dependencies / ContentPackFor / UpdateKeys / EntryDll；
///    - 首次修改前自动将原版 manifest.json 字节级备份为 `manifest.json.stardewnw_orig`，支持 100% 无损一键还原。
/// 2. 方案 B（缺汉化 MOD 一键自动生成 `i18n/zh.json`）：
///    - 容错解析 SMAPI JSONC 格式的 `i18n/default.json`（保留 URL 里的 `//`，去除注释与尾逗号）；
///    - 严格保护 `{{变量}}`、`{0}`、`#$b#`、`#$e#`、`$h`、`%farm` 等全部 SMAPI 对话脚本控制符不被机翻破坏；
///    - 写入标准合法 UTF-8 JSON 至同目录 `i18n/zh.json` 并附 `.stardewnw_zh_gen` 标记，支持随时一键删除还原。
class LocalModPatcherService {
  /// 安全剥离 JSONC 注释（`//`、`/* */`）、UTF-8 BOM 与尾逗号，严格保护字符串字面量内部的 `//`（如 URL）
  @visibleForTesting
  static String stripJsoncComments(String input) {
    var src = input;
    if (src.startsWith('\uFEFF')) src = src.substring(1);

    final buf = StringBuffer();
    bool inString = false;
    bool escaped = false;
    int i = 0;
    final len = src.length;

    while (i < len) {
      final c = src[i];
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
        } else if (c == '/' && i + 1 < len && src[i + 1] == '/') {
          i += 2;
          while (i < len && src[i] != '\n') {
            i++;
          }
        } else if (c == '/' && i + 1 < len && src[i + 1] == '*') {
          i += 2;
          while (i + 1 < len && !(src[i] == '*' && src[i + 1] == '/')) {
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

  /// 安全解析 JSONC 对象为 `Map<String, dynamic>`
  @visibleForTesting
  static Map<String, dynamic>? parseJsoncObject(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final cleaned = stripJsoncComments(raw);
      final decoded = jsonDecode(cleaned);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  /// 构造修改顶层 `"Name"` 后的合法 manifest.json 字符串（绝不触碰 UniqueID / Dependencies / UpdateKeys）
  @visibleForTesting
  static String? buildLocalizedManifestContent({
    required String rawManifestText,
    required String zhDisplayName,
  }) {
    final map = parseJsoncObject(rawManifestText);
    if (map == null) return null;
    final uniqueId = (map['UniqueID'] ?? '').toString().trim();
    final origName = (map['Name'] ?? '').toString().trim();
    if (uniqueId.isEmpty || origName.isEmpty) return null;

    final zhClean = zhDisplayName.trim();
    if (zhClean.isEmpty || zhClean == origName) return null;

    // 防止重复套娃：若 Name 已经含中文则保持原样不二次包裹
    if (RegExp(r'[\u4e00-\u9fa5]').hasMatch(origName)) return null;

    final updated = Map<String, dynamic>.from(map);
    updated['Name'] = '$zhClean ($origName)';

    final serialized = const JsonEncoder.withIndent('  ').convert(updated);
    // 写入前强制二次解析自检，100% 保证合法 JSON 绝不破坏 SMAPI 加载
    final verify = jsonDecode(serialized);
    if (verify is! Map || verify['UniqueID'] != uniqueId) return null;
    return serialized;
  }

  /// 保护 SMAPI i18n 字符串中的全部插值变量与星露谷对话控制符（`{{var}}`、`{0}`、`#$b#`、`$h`、`%farm`、`^`、URL）
  @visibleForTesting
  static ({String masked, Map<String, String> tokens}) protectSmapiI18nTokens(
    String raw,
  ) {
    final tokens = <String, String>{};
    int idx = 0;

    final masked = raw.replaceAllMapped(
      RegExp(
        r'(\{\{[^}]+\}\}|'
        r'\{\d+(?::[^}]+)?\}|'
        r'#\$[a-zA-Z0-9_]+#|'
        r'\$[a-zA-Z0-9_]+|'
        r'%[a-zA-Z_]+|'
        r'https?://[^\s\)\]]+|'
        r'\^)',
      ),
      (m) {
        final key = '@@V${idx++}@@';
        tokens[key] = m.group(0)!;
        return key;
      },
    );
    return (masked: masked, tokens: tokens);
  }

  /// 将翻译结果中的占位符精准还原为原始 SMAPI 变量与星露谷对话控制符
  @visibleForTesting
  static String restoreSmapiI18nTokens(
    String translated,
    Map<String, String> tokens,
  ) {
    var out = translated;
    for (final entry in tokens.entries) {
      final numPart = entry.key.replaceAll(RegExp(r'[^0-9]'), '');
      out = out.replaceAll(entry.key, entry.value);
      out = out.replaceAll(
        RegExp('@+\\s*[vV]\\s*$numPart\\s*@+'),
        entry.value,
      );
    }
    return out;
  }

  /// ==================== 方案 A：GMCM 游戏内列表名汉化与还原 ====================

  /// 为单个已安装 MOD 汉化游戏内显示名称（manifest.json `"Name"` -> `"中文名 (英文原名)"` + 自动原版备份）
  static Future<bool> localizeModDisplayName({
    required String modsDir,
    required String folderName,
    required String manifestRelPath,
    required String zhDisplayName,
    required bool useAndroidShizuku,
  }) async {
    final rel =
        manifestRelPath.trim().isNotEmpty ? manifestRelPath : 'manifest.json';
    final raw = await _readText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: rel,
      useAndroidShizuku: useAndroidShizuku,
    );
    if (raw.trim().isEmpty) return false;

    final nextJson = buildLocalizedManifestContent(
      rawManifestText: raw,
      zhDisplayName: zhDisplayName,
    );
    if (nextJson == null) return false;

    return _writeText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: rel,
      content: nextJson,
      backupIfAbsent: true,
      useAndroidShizuku: useAndroidShizuku,
    );
  }

  /// 一键还原单个 MOD 的原版英文 manifest.json（100% 字节级从 .stardewnw_orig 恢复）
  static Future<bool> restoreModDisplayName({
    required String modsDir,
    required String folderName,
    required String manifestRelPath,
    required bool useAndroidShizuku,
  }) async {
    final rel =
        manifestRelPath.trim().isNotEmpty ? manifestRelPath : 'manifest.json';
    return _restoreOrDelete(
      modsDir: modsDir,
      folderName: folderName,
      relPath: rel,
      restoreFromBackup: true,
      useAndroidShizuku: useAndroidShizuku,
    );
  }

  /// ==================== 方案 B：i18n/default.json 一键机翻生成 i18n/zh.json ====================

  /// 读取并预览目标 MOD 的 `i18n/default.json` 有效字符串条目数（用于提前告知超大包数量）
  static Future<int> countI18nEntries({
    required String modsDir,
    required String folderName,
    required String i18nDefaultRelPath,
    required bool useAndroidShizuku,
  }) async {
    if (i18nDefaultRelPath.trim().isEmpty) return 0;
    final raw = await _readText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: i18nDefaultRelPath,
      useAndroidShizuku: useAndroidShizuku,
    );
    final map = parseJsoncObject(raw);
    if (map == null) return 0;
    return map.values.where((v) => v is String && v.trim().isNotEmpty).length;
  }

  /// 读取 `i18n/default.json` -> 保护全部 SMAPI 变量 -> 批量翻译 -> 写出合法 `i18n/zh.json` 与 `.stardewnw_zh_gen` 标记
  /// 返回成功翻译并写入的条目总数；若失败抛出清晰中文异常。
  static Future<int> generateMachineZhI18n({
    required String modsDir,
    required String folderName,
    required String i18nDefaultRelPath,
    required TranslationService translationService,
    required bool useAndroidShizuku,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (i18nDefaultRelPath.trim().isEmpty) {
      throw Exception('该模组目录下未找到 i18n/default.json 英文语言文件');
    }

    final raw = await _readText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: i18nDefaultRelPath,
      useAndroidShizuku: useAndroidShizuku,
    );
    if (raw.trim().isEmpty) {
      throw Exception('无法读取 $i18nDefaultRelPath 内容');
    }

    final sourceMap = parseJsoncObject(raw);
    if (sourceMap == null || sourceMap.isEmpty) {
      throw Exception('$i18nDefaultRelPath 格式无法解析或为空');
    }

    final keys = <String>[];
    final maskedValues = <String>[];
    final tokenMaps = <Map<String, String>>[];
    final outputMap = <String, dynamic>{};

    for (final entry in sourceMap.entries) {
      final v = entry.value;
      if (v is! String) {
        outputMap[entry.key] = v;
        continue;
      }
      if (v.trim().isEmpty) {
        outputMap[entry.key] = v;
        continue;
      }
      final protected = protectSmapiI18nTokens(v);
      keys.add(entry.key);
      maskedValues.add(protected.masked);
      tokenMaps.add(protected.tokens);
      outputMap[entry.key] = v;
    }

    if (keys.isEmpty) {
      throw Exception('语言文件中没有可翻译的文本条目');
    }

    // 分批翻译（每批 30 条，避免超大包阻塞并支持实时进度反馈与取消）
    const chunkSize = 30;
    int done = 0;
    final total = keys.length;
    onProgress?.call(0, total);

    for (int start = 0; start < total; start += chunkSize) {
      if (isCancelled?.call() == true) {
        throw Exception('已取消机翻生成');
      }
      final end = (start + chunkSize < total) ? start + chunkSize : total;
      final subTexts = maskedValues.sublist(start, end);
      final translatedSub =
          await translationService.translateBatchToZh(subTexts);

      for (int i = 0; i < subTexts.length && i < translatedSub.length; i++) {
        final idx = start + i;
        final restored = restoreSmapiI18nTokens(
          translatedSub[i],
          tokenMaps[idx],
        );
        outputMap[keys[idx]] = restored.isNotEmpty
            ? restored
            : sourceMap[keys[idx]];
      }
      done = end;
      onProgress?.call(done, total);
    }

    final zhJsonContent = const JsonEncoder.withIndent('  ').convert(outputMap);
    // 写入前自检 JSON 合法性
    jsonDecode(zhJsonContent);

    final i18nDirRel = p.posix.dirname(i18nDefaultRelPath.replaceAll('\\', '/'));
    final zhRelPath = i18nDirRel == '.' || i18nDirRel.isEmpty
        ? 'zh.json'
        : '$i18nDirRel/zh.json';
    final markerRelPath = i18nDirRel == '.' || i18nDirRel.isEmpty
        ? '.stardewnw_zh_gen'
        : '$i18nDirRel/.stardewnw_zh_gen';

    final ok = await _writeText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: zhRelPath,
      content: zhJsonContent,
      backupIfAbsent: false,
      useAndroidShizuku: useAndroidShizuku,
    );
    if (!ok) {
      throw Exception('写入 $zhRelPath 失败，请检查目录权限或 Shizuku 连接状态');
    }

    await _writeText(
      modsDir: modsDir,
      folderName: folderName,
      relPath: markerRelPath,
      content: 'generated_by=StardewNW\nsource=$i18nDefaultRelPath\n',
      backupIfAbsent: false,
      useAndroidShizuku: useAndroidShizuku,
    );

    return total;
  }

  /// 一键删除由星露谷NW生成的机翻 `i18n/zh.json` 及其伴生标记（零残留还原）
  static Future<bool> deleteGeneratedZhI18n({
    required String modsDir,
    required String folderName,
    required String i18nDefaultRelPath,
    required bool useAndroidShizuku,
  }) async {
    final baseRel = i18nDefaultRelPath.trim().isNotEmpty
        ? i18nDefaultRelPath.replaceAll('\\', '/')
        : 'i18n/default.json';
    final i18nDirRel = p.posix.dirname(baseRel);
    final zhRelPath = i18nDirRel == '.' || i18nDirRel.isEmpty
        ? 'zh.json'
        : '$i18nDirRel/zh.json';
    final markerRelPath = i18nDirRel == '.' || i18nDirRel.isEmpty
        ? '.stardewnw_zh_gen'
        : '$i18nDirRel/.stardewnw_zh_gen';

    final delZh = await _restoreOrDelete(
      modsDir: modsDir,
      folderName: folderName,
      relPath: zhRelPath,
      restoreFromBackup: false,
      useAndroidShizuku: useAndroidShizuku,
    );
    await _restoreOrDelete(
      modsDir: modsDir,
      folderName: folderName,
      relPath: markerRelPath,
      restoreFromBackup: false,
      useAndroidShizuku: useAndroidShizuku,
    );
    return delZh;
  }

  /// ==================== 底层双端统一文件原语 ====================

  static Future<String> _readText({
    required String modsDir,
    required String folderName,
    required String relPath,
    required bool useAndroidShizuku,
  }) async {
    if (Platform.isAndroid && useAndroidShizuku) {
      return AndroidStorageService.shizukuReadModTextFile(
        modsDir: modsDir,
        folderName: folderName,
        relPath: relPath,
      );
    }
    final modRoot = Directory(p.join(modsDir, folderName));
    final canonicalRoot = p.canonicalize(modRoot.path);
    final targetPath = p.canonicalize(p.join(canonicalRoot, relPath));
    if (!p.isWithin(canonicalRoot, targetPath)) return '';
    final file = File(targetPath);
    if (!await file.exists()) return '';
    return file.readAsString();
  }

  static Future<bool> _writeText({
    required String modsDir,
    required String folderName,
    required String relPath,
    required String content,
    required bool backupIfAbsent,
    required bool useAndroidShizuku,
  }) async {
    if (Platform.isAndroid && useAndroidShizuku) {
      return AndroidStorageService.shizukuWriteModTextFile(
        modsDir: modsDir,
        folderName: folderName,
        relPath: relPath,
        content: content,
        backupIfAbsent: backupIfAbsent,
      );
    }
    try {
      final modRoot = Directory(p.join(modsDir, folderName));
      if (!await modRoot.exists()) return false;
      final canonicalRoot = p.canonicalize(modRoot.path);
      final targetPath = p.canonicalize(p.join(canonicalRoot, relPath));
      if (!p.isWithin(canonicalRoot, targetPath)) return false;

      final target = File(targetPath);
      await target.parent.create(recursive: true);
      if (backupIfAbsent && await target.exists()) {
        final backup = File('$targetPath.stardewnw_orig');
        if (!await backup.exists()) {
          await target.copy(backup.path);
        }
      }
      await target.writeAsString(content, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _restoreOrDelete({
    required String modsDir,
    required String folderName,
    required String relPath,
    required bool restoreFromBackup,
    required bool useAndroidShizuku,
  }) async {
    if (Platform.isAndroid && useAndroidShizuku) {
      return AndroidStorageService.shizukuRestoreOrDeleteModFile(
        modsDir: modsDir,
        folderName: folderName,
        relPath: relPath,
        restoreFromBackup: restoreFromBackup,
      );
    }
    try {
      final modRoot = Directory(p.join(modsDir, folderName));
      if (!await modRoot.exists()) return false;
      final canonicalRoot = p.canonicalize(modRoot.path);
      final targetPath = p.canonicalize(p.join(canonicalRoot, relPath));
      if (!p.isWithin(canonicalRoot, targetPath)) return false;

      final target = File(targetPath);
      if (restoreFromBackup) {
        final backup = File('$targetPath.stardewnw_orig');
        if (!await backup.exists()) return false;
        await backup.copy(target.path);
        await backup.delete();
        return true;
      } else {
        if (await target.exists()) await target.delete();
        return true;
      }
    } catch (_) {
      return false;
    }
  }
}
