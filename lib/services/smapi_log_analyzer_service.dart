import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'android_storage_service.dart';
import 'local_mod_catalog_service.dart';
import 'local_mod_health_service.dart';

/// SMAPI 日志诊断问题分类
enum SmapiLogIssueType {
  missingDependency('缺少前置'),
  incompatible('版本不兼容'),
  duplicateMod('重复安装'),
  invalidStructure('目录结构错误'),
  runtimeError('红字报错'),
  loadFailed('加载失败');

  const SmapiLogIssueType(this.label);
  final String label;
}

/// 单条从 SMAPI 日志中提炼出的故障问题（已翻译为中文排查人话）
class SmapiLogIssue {
  const SmapiLogIssue({
    required this.type,
    required this.modName,
    required this.zhTitle,
    required this.zhAdvice,
    required this.rawMessage,
    this.occurrences = 1,
    this.missingDepIds = const [],
    this.matchedFolderName,
    this.matchedEnabled,
  });

  final SmapiLogIssueType type;
  final String modName;
  final String zhTitle;
  final String zhAdvice;
  final String rawMessage;
  final int occurrences;

  /// 若属于缺少前置，记录日志里点名的缺失 UniqueID 或前置名
  final List<String> missingDepIds;

  /// 智能反查到的本机 Mods 目录下对应文件夹名（供急救箱直接「一键禁用」）
  final String? matchedFolderName;
  final bool? matchedEnabled;
}

/// SMAPI 日志里提示的可更新模组条目
class SmapiLogUpdateHint {
  const SmapiLogUpdateHint({
    required this.modName,
    required this.currentVersion,
    required this.latestVersion,
    this.url = '',
  });

  final String modName;
  final String currentVersion;
  final String latestVersion;
  final String url;
}

/// 完整的 SMAPI 日志急救箱诊断报告
class SmapiLogReport {
  const SmapiLogReport({
    required this.logPath,
    required this.smapiVersion,
    required this.gameVersion,
    required this.platformInfo,
    required this.loadedModsCount,
    required this.issues,
    required this.updateHints,
    this.lastModified,
  });

  final String logPath;
  final String smapiVersion;
  final String gameVersion;
  final String platformInfo;
  final int loadedModsCount;
  final List<SmapiLogIssue> issues;
  final List<SmapiLogUpdateHint> updateHints;
  final DateTime? lastModified;

  bool get isHealthy => issues.isEmpty;

  /// 生成一份清晰的中文诊断摘要（支持一键复制求助或留存）
  String buildReadableSummary() {
    final buf = StringBuffer()
      ..writeln('【星露谷NW · SMAPI 日志诊断报告】')
      ..writeln(
        '环境：SMAPI ${smapiVersion.isEmpty ? "未知" : smapiVersion} | '
        '星露谷 ${gameVersion.isEmpty ? "未知" : gameVersion} | '
        '已加载 $loadedModsCount 个模组',
      );
    if (logPath.isNotEmpty) {
      buf.writeln('日志路径：$logPath');
    }
    buf.writeln('');
    if (issues.isEmpty) {
      buf.writeln('✅ 未检测到跳过的模组或红字崩溃错误，运行状态健康！');
    } else {
      buf.writeln('⚠️ 共发现 ${issues.length} 项异常：');
      for (int i = 0; i < issues.length; i++) {
        final item = issues[i];
        final cnt = item.occurrences > 1 ? '（出现 ${item.occurrences} 次）' : '';
        buf.writeln(
          '${i + 1}. [${item.type.label}] ${item.modName}$cnt — ${item.zhTitle}',
        );
        buf.writeln('   建议：${item.zhAdvice}');
      }
    }
    if (updateHints.isNotEmpty) {
      buf.writeln('');
      buf.writeln('🔄 SMAPI 提示可更新模组（${updateHints.length} 个）：');
      for (final u in updateHints) {
        buf.writeln('• ${u.modName}：${u.currentVersion} → ${u.latestVersion}');
      }
    }
    return buf.toString().trim();
  }
}

/// 原始日志加载结果
class SmapiRawLogLoadResult {
  const SmapiRawLogLoadResult({
    required this.found,
    this.path = '',
    this.content = '',
    this.lastModified,
    this.errorMessage,
  });

  final bool found;
  final String path;
  final String content;
  final DateTime? lastModified;
  final String? errorMessage;
}

/// SMAPI 日志「红字崩溃急救箱」读取与智能中文诊断引擎（Windows 与 Android Shizuku 双端支持）
class SmapiLogAnalyzerService {
  /// 自动读取本机最新一份 SMAPI 运行/崩溃日志
  static Future<SmapiRawLogLoadResult> loadLatestLog({
    required String modsDir,
    required bool useAndroidShizuku,
  }) async {
    if (Platform.isAndroid) {
      if (useAndroidShizuku) {
        try {
          final map = await AndroidStorageService.shizukuReadSmapiErrorLog(
            modsDir: modsDir,
          );
          if (map['found'] == true) {
            final ms = int.tryParse(map['lastModifiedMs']?.toString() ?? '');
            return SmapiRawLogLoadResult(
              found: true,
              path: (map['path'] ?? '').toString(),
              content: (map['content'] ?? '').toString(),
              lastModified: ms != null
                  ? DateTime.fromMillisecondsSinceEpoch(ms)
                  : null,
            );
          }
          return SmapiRawLogLoadResult(
            found: false,
            errorMessage: map['error']?.toString() ??
                '未找到 SMAPI-latest.txt。请先打开一次 SMAPI 手机版启动游戏生成日志后再试，或点击下方手动导入日志文件。',
          );
        } catch (e) {
          return SmapiRawLogLoadResult(
            found: false,
            errorMessage: '通过 Shizuku 读取 SMAPI 日志失败：$e',
          );
        }
      }
      // 非 Shizuku 安卓路径尝试公共目录
      final candidates = [
        File('/storage/emulated/0/StardewValley/ErrorLogs/SMAPI-latest.txt'),
        File('/storage/emulated/0/StardewValley/ErrorLogs/SMAPI-crash.txt'),
      ];
      return _readLatestFromFiles(candidates);
    }

    // Windows / macOS / Linux 桌面端标准 ErrorLogs 路径
    final candidates = <File>[];
    final appData = Platform.environment['APPDATA'] ?? '';
    if (appData.isNotEmpty) {
      candidates.add(
        File(p.join(appData, 'StardewValley', 'ErrorLogs', 'SMAPI-latest.txt')),
      );
      candidates.add(
        File(p.join(appData, 'StardewValley', 'ErrorLogs', 'SMAPI-crash.txt')),
      );
    }
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
    if (home.isNotEmpty) {
      candidates.add(
        File(p.join(home, '.config', 'StardewValley', 'ErrorLogs', 'SMAPI-latest.txt')),
      );
      candidates.add(
        File(p.join(home, '.config', 'StardewValley', 'ErrorLogs', 'SMAPI-crash.txt')),
      );
    }
    if (modsDir.trim().isNotEmpty) {
      final parent = p.dirname(modsDir.trim());
      candidates.add(File(p.join(parent, 'ErrorLogs', 'SMAPI-latest.txt')));
    }
    return _readLatestFromFiles(candidates);
  }

  /// 读取用户手动导入的任意 SMAPI 日志 `.txt` 文件
  static Future<SmapiRawLogLoadResult> loadFromFilePath(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return const SmapiRawLogLoadResult(
        found: false,
        errorMessage: '所选日志文件不存在。',
      );
    }
    return _readSingleFile(file);
  }

  static Future<SmapiRawLogLoadResult> _readLatestFromFiles(
    List<File> files,
  ) async {
    File? latest;
    DateTime? latestTime;
    for (final f in files) {
      try {
        if (!await f.exists()) continue;
        final stat = await f.stat();
        if (stat.size <= 0) continue;
        if (latestTime == null || stat.modified.isAfter(latestTime)) {
          latest = f;
          latestTime = stat.modified;
        }
      } catch (_) {}
    }
    if (latest == null) {
      return const SmapiRawLogLoadResult(
        found: false,
        errorMessage:
            '未在本机找到 SMAPI-latest.txt。请先通过 SMAPI 启动一次星露谷物语，或点击「手动导入日志」选择任意 .txt 日志文件。',
      );
    }
    return _readSingleFile(latest);
  }

  static Future<SmapiRawLogLoadResult> _readSingleFile(File file) async {
    try {
      final stat = await file.stat();
      final bytes = await file.readAsBytes();
      final content = utf8.decode(bytes, allowMalformed: true);
      return SmapiRawLogLoadResult(
        found: true,
        path: file.path,
        content: content,
        lastModified: stat.modified,
      );
    } catch (e) {
      return SmapiRawLogLoadResult(
        found: false,
        path: file.path,
        errorMessage: '读取日志文件失败：$e',
      );
    }
  }

  /// 核心纯解析方法：解析 `SMAPI-latest.txt` / `SMAPI-crash.txt` 并生成面向中文玩家的崩溃急救报告
  static SmapiLogReport analyzeLogText(
    String logText, {
    String logPath = '',
    DateTime? lastModified,
    List<LocalModHealthInput> installedMods = const [],
  }) {
    final lines = logText.replaceAll('\r\n', '\n').split('\n');
    String smapiVersion = '';
    String gameVersion = '';
    String platformInfo = '';
    int loadedModsCount = 0;

    final headerReg = RegExp(
      r'SMAPI\s+([\d.a-zA-Z\-]+)\s+with\s+Stardew Valley\s+([\d.a-zA-Z\-]+)\s+on\s+(.+)$',
    );
    final loadedReg = RegExp(r'Loaded\s+(\d+)\s+mods?:', caseSensitive: false);
    final linePrefixReg = RegExp(
      r'^\[\d{2}:\d{2}:\d{2}\s+(TRACE|DEBUG|INFO|ALERT|WARN|ERROR)\s+([^\]]+)\]\s?(.*)$',
    );

    final issues = <SmapiLogIssue>[];
    final updateHints = <SmapiLogUpdateHint>[];

    // 聚合运行时 ERROR 红字（key = sourceMod + 归一化摘要）
    final runtimeErrorAgg = <String,
        ({
          String modName,
          String rawMsg,
          String zhTitle,
          String zhAdvice,
          int count,
        })>{};

    bool inSkippedBlock = false;
    bool inUpdateBlock = false;

    LocalModHealthInput? matchLocalMod(String rawModName) {
      final clean = rawModName.trim();
      if (clean.isEmpty || installedMods.isEmpty) return null;
      final cleanLower = clean.toLowerCase();
      final core =
          LocalModCatalogService.stripSubmoduleSuffixes(clean).toLowerCase();

      for (final m in installedMods) {
        final eng = LocalModCatalogService.extractOriginalEnglishName(m.name)
            .toLowerCase();
        final folderClean = m.folderName.replaceFirst(RegExp(r'^\.+'), '').toLowerCase();
        if (eng == cleanLower ||
            m.name.toLowerCase() == cleanLower ||
            folderClean == cleanLower ||
            m.uniqueId.toLowerCase() == cleanLower) {
          return m;
        }
      }
      if (core.length >= 4) {
        for (final m in installedMods) {
          final eng = LocalModCatalogService.extractOriginalEnglishName(m.name)
              .toLowerCase();
          final folderClean =
              m.folderName.replaceFirst(RegExp(r'^\.+'), '').toLowerCase();
          if (eng.contains(core) ||
              core.contains(eng) && eng.length >= 5 ||
              folderClean.contains(core)) {
            return m;
          }
        }
      }
      return null;
    }

    for (final rawLine in lines) {
      final m = linePrefixReg.firstMatch(rawLine);
      if (m == null) continue;
      final level = m.group(1)!.toUpperCase();
      final source = m.group(2)!.trim();
      final body = m.group(3) ?? '';
      final bodyTrim = body.trim();

      if (smapiVersion.isEmpty) {
        final hm = headerReg.firstMatch(bodyTrim);
        if (hm != null) {
          smapiVersion = hm.group(1)!.trim();
          gameVersion = hm.group(2)!.trim();
          platformInfo = hm.group(3)!.trim();
        }
      }
      if (loadedModsCount == 0) {
        final lm = loadedReg.firstMatch(bodyTrim);
        if (lm != null) {
          loadedModsCount = int.tryParse(lm.group(1)!) ?? 0;
        }
      }

      // 识别 Skipped mods 区块起止
      if (source == 'SMAPI' &&
          RegExp(r'^Skipped mods\s*$', caseSensitive: false).hasMatch(bodyTrim)) {
        inSkippedBlock = true;
        inUpdateBlock = false;
        continue;
      }
      if (source == 'SMAPI' &&
          RegExp(r'^You can update \d+ mods?:', caseSensitive: false)
              .hasMatch(bodyTrim)) {
        inUpdateBlock = true;
        inSkippedBlock = false;
        continue;
      }

      if (inSkippedBlock) {
        if (source != 'SMAPI' ||
            (bodyTrim.isNotEmpty &&
                !body.startsWith(' ') &&
                !bodyTrim.startsWith('-') &&
                !bodyTrim.startsWith('These mods') &&
                !bodyTrim.startsWith('Patched'))) {
          inSkippedBlock = false;
        } else if (bodyTrim.startsWith('- ')) {
          final parsed = _parseSkippedModLine(
            bodyTrim.substring(2).trim(),
            matchLocalMod,
          );
          if (parsed != null) issues.add(parsed);
          continue;
        }
      }

      if (inUpdateBlock) {
        if (source != 'SMAPI' ||
            (bodyTrim.isNotEmpty && !bodyTrim.startsWith('- ') && !body.startsWith(' '))) {
          inUpdateBlock = false;
        } else {
          final um = RegExp(
            r'^(.+?)\s+([\d.a-zA-Z\-]+)\s*:\s*(https?://\S+)?\s*\(you have\s+([\d.a-zA-Z\-]+)\)',
            caseSensitive: false,
          ).firstMatch(bodyTrim);
          if (um != null) {
            updateHints.add(
              SmapiLogUpdateHint(
                modName: um.group(1)!.trim(),
                latestVersion: um.group(2)!.trim(),
                url: (um.group(3) ?? '').trim(),
                currentVersion: um.group(4)!.trim(),
              ),
            );
          }
          continue;
        }
      }

      // 捕获 ERROR 级别的运行时红字（跳过纯堆栈跟踪行和已在 Skipped 区块里记录的重复项）
      if (level == 'ERROR') {
        if (bodyTrim.isEmpty ||
            bodyTrim.startsWith('at ') ||
            bodyTrim.startsWith('---') ||
            bodyTrim.startsWith('Skipped mods') ||
            bodyTrim.startsWith('These mods could not be added') ||
            bodyTrim.startsWith('- ')) {
          continue;
        }

        final targetModName =
            _extractFaultyModFromError(source, bodyTrim) ?? source;
        final translated = _translateRuntimeError(targetModName, bodyTrim);
        final aggKey =
            '${targetModName.toLowerCase()}|${translated.zhTitle}';
        final prev = runtimeErrorAgg[aggKey];
        if (prev == null) {
          runtimeErrorAgg[aggKey] = (
            modName: targetModName,
            rawMsg: bodyTrim,
            zhTitle: translated.zhTitle,
            zhAdvice: translated.zhAdvice,
            count: 1,
          );
        } else {
          runtimeErrorAgg[aggKey] = (
            modName: prev.modName,
            rawMsg: prev.rawMsg,
            zhTitle: prev.zhTitle,
            zhAdvice: prev.zhAdvice,
            count: prev.count + 1,
          );
        }
      }
    }

    // 汇总运行时红字问题（按出现次数降序排列，最严重刷屏的排前面）
    final aggList = runtimeErrorAgg.values.toList()
      ..sort((a, b) => b.count.compareTo(a.count));
    for (final e in aggList) {
      final matched = matchLocalMod(e.modName);
      issues.add(
        SmapiLogIssue(
          type: SmapiLogIssueType.runtimeError,
          modName: e.modName,
          zhTitle: e.zhTitle,
          zhAdvice: e.zhAdvice,
          rawMessage: e.rawMsg,
          occurrences: e.count,
          matchedFolderName: matched?.folderName,
          matchedEnabled: matched?.enabled,
        ),
      );
    }

    return SmapiLogReport(
      logPath: logPath,
      smapiVersion: smapiVersion,
      gameVersion: gameVersion,
      platformInfo: platformInfo,
      loadedModsCount: loadedModsCount,
      issues: issues,
      updateHints: updateHints,
      lastModified: lastModified,
    );
  }

  static SmapiLogIssue? _parseSkippedModLine(
    String entry,
    LocalModHealthInput? Function(String) matchLocalMod,
  ) {
    final becauseIdx = entry.toLowerCase().indexOf(' because ');
    final modPart =
        becauseIdx > 0 ? entry.substring(0, becauseIdx).trim() : entry;
    final reasonPart =
        becauseIdx > 0 ? entry.substring(becauseIdx + 9).trim() : '';
    final modName = modPart
        .replaceFirst(RegExp(r'\s+v?\d+\.\d+(?:\.\d+)*[^\s]*$'), '')
        .trim();
    final lowerReason = reasonPart.toLowerCase();
    final matched = matchLocalMod(modName);

    // 1. 缺少必需前置
    if (lowerReason.contains('requires mods which aren\'t installed') ||
        lowerReason.contains('requires ') && lowerReason.contains('which isn\'t installed') ||
        lowerReason.contains('needs the ')) {
      final deps = <String>[];
      final parenMatch = RegExp(r'\(([^)]+)\)').firstMatch(reasonPart);
      if (parenMatch != null) {
        for (final part in parenMatch.group(1)!.split(',')) {
          final clean = part.split(':').first.trim();
          if (clean.isNotEmpty) deps.add(clean);
        }
      }
      final needsMatch = RegExp(
        r"needs the '([^']+)' mod",
        caseSensitive: false,
      ).firstMatch(reasonPart);
      if (needsMatch != null && deps.isEmpty) {
        deps.add(needsMatch.group(1)!.trim());
      }
      final depText = deps.isNotEmpty
          ? deps.map(LocalModHealthService.friendlyNameForUniqueId).join('、')
          : '必要前置模组';
      return SmapiLogIssue(
        type: SmapiLogIssueType.missingDependency,
        modName: modName,
        zhTitle: '缺少前置模组：$depText',
        zhAdvice: '安装并启用缺失的前置模组后即可正常加载，或暂时禁用该模组。',
        rawMessage: entry,
        missingDepIds: deps,
        matchedFolderName: matched?.folderName,
        matchedEnabled: matched?.enabled,
      );
    }

    // 2. 版本不兼容 / 过期失效
    if (lowerReason.contains('no longer compatible') ||
        lowerReason.contains('not compatible') ||
        lowerReason.contains('requires smapi') ||
        lowerReason.contains('update this mod')) {
      return SmapiLogIssue(
        type: SmapiLogIssueType.incompatible,
        modName: modName,
        zhTitle: '模组版本过期或与当前 1.6 / SMAPI 不兼容',
        zhAdvice: '请前往原 MOD 查看是否有 1.6 新版，若已停更建议直接禁用卸载。',
        rawMessage: entry,
        matchedFolderName: matched?.folderName,
        matchedEnabled: matched?.enabled,
      );
    }

    // 3. 重复安装多份
    if (lowerReason.contains('multiple copies') ||
        lowerReason.contains('duplicate')) {
      return SmapiLogIssue(
        type: SmapiLogIssueType.duplicateMod,
        modName: modName,
        zhTitle: '重复安装了多份相同模组',
        zhAdvice: 'Mods 文件夹中存在两个相同 UniqueID 的副本，在本地模组删掉旧的那一份即可。',
        rawMessage: entry,
        matchedFolderName: matched?.folderName,
        matchedEnabled: matched?.enabled,
      );
    }

    // 4. 缺少 manifest.json / 空文件夹 / 纯图片替换包被当普通模组装进去了
    if (lowerReason.contains('none of them are manifest.json') ||
        lowerReason.contains('empty folder') ||
        lowerReason.contains('manifest.json')) {
      return SmapiLogIssue(
        type: SmapiLogIssueType.invalidStructure,
        modName: modName,
        zhTitle: '文件夹内缺少有效的 manifest.json',
        zhAdvice: '这可能是纯图片/资源替换补丁、解压套娃过深或损坏的压缩包；建议删除后用星露谷NW重新安装。',
        rawMessage: entry,
        matchedFolderName: matched?.folderName,
        matchedEnabled: matched?.enabled,
      );
    }

    // 5. 其他加载失败（DLL 失败 / 嵌套太深 / 通用原因）
    return SmapiLogIssue(
      type: SmapiLogIssueType.loadFailed,
      modName: modName,
      zhTitle: 'SMAPI 跳过了该模组（加载失败）',
      zhAdvice: reasonPart.isNotEmpty
          ? '原文原因：$reasonPart。建议检查是否为仅限 PC 的 .dll 模组或尝试更新重装。'
          : '建议暂时禁用该模组或前往原 MOD 页面确认兼容性。',
      rawMessage: entry,
      matchedFolderName: matched?.folderName,
      matchedEnabled: matched?.enabled,
    );
  }

  static String? _extractFaultyModFromError(String source, String body) {
    if (source != 'SMAPI' && source != 'game') return source;
    final m1 = RegExp(
      r'^(?:The\s+)?(.+?)\s+(?:mod\s+)?failed\s+in\b',
      caseSensitive: false,
    ).firstMatch(body);
    if (m1 != null) return m1.group(1)!.trim();
    final m2 = RegExp(
      r'mod\s+([^:]+?)\s+(?:crashed|threw|encountered)',
      caseSensitive: false,
    ).firstMatch(body);
    if (m2 != null) return m2.group(1)!.trim();
    return null;
  }

  static ({String zhTitle, String zhAdvice}) _translateRuntimeError(
    String modName,
    String rawMsg,
  ) {
    final lower = rawMsg.toLowerCase();
    if (lower.contains('jsonreaderexception') ||
        lower.contains('invalid json') ||
        lower.contains('failed parsing') ||
        lower.contains('couldn\'t parse')) {
      return (
        zhTitle: 'JSON 配置文件或汉化文件语法损坏',
        zhAdvice: '通常是某个汉化包或 config.json 漏了逗号/引号；可尝试还原该模组的汉化或重装模组。',
      );
    }
    if (lower.contains('missingmethodexception') ||
        lower.contains('typeloadexception') ||
        lower.contains('filenotfoundexception') && lower.contains('.dll')) {
      return (
        zhTitle: '模组代码与当前星露谷 1.6 / SMAPI 版本不匹配',
        zhAdvice: '属于旧版 C# 插件调用了已变更的游戏接口，请前往原 MOD 更新至最新版，或暂时禁用该模组。',
      );
    }
    if (lower.contains('contentloadexception') ||
        lower.contains('couldn\'t load asset') ||
        lower.contains('missing asset') ||
        lower.contains('filenotfoundexception')) {
      return (
        zhTitle: '缺失素材图片或资源文件路径找不到',
        zhAdvice: '常见于替换补丁覆盖错了目录，或模组压缩包不完整；建议重新下载安装该模组。',
      );
    }
    if (lower.contains('nullreferenceexception')) {
      return (
        zhTitle: '运行期空指针异常（NullReference）',
        zhAdvice: '大概率是与其他同类型模组冲突，或该模组在当前版本存在 Bug；建议先禁用测试是否恢复正常。',
      );
    }
    if (lower.contains('keynotfoundexception') ||
        lower.contains('duplicate key')) {
      return (
        zhTitle: '模组数据键值冲突或缺失条目',
        zhAdvice: '通常是因为同时启用了两个修改同一 NPC/物品/地图的冲突模组，建议排查近期新装模组。',
      );
    }
    return (
      zhTitle: '运行期红字报错',
      zhAdvice: '如果游戏出现闪退、黑屏或卡顿，建议先尝试暂时禁用「$modName」排查。',
    );
  }
}
