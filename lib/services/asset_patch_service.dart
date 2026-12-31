import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'android_storage_service.dart';

/// 压缩包内的单个补丁资源条目
class PatchZipEntry {
  const PatchZipEntry({
    required this.rawEntryPath,
    required this.normalizedRelPath,
    required this.fileName,
    required this.sizeBytes,
  });

  /// 压缩包内原始路径（用于精准从 zip 提取字节流）
  final String rawEntryPath;

  /// 剥除无效顶层包装外壳后的相对路径（例如 `assets/Robin.png` 或 `Robin.png`）
  final String normalizedRelPath;

  /// 文件名（含扩展名，如 `Robin.png`）
  final String fileName;

  /// 文件大小（字节）
  final int sizeBytes;
}

/// 压缩包预检分析结果
class ZipPatchInspection {
  const ZipPatchInspection({
    required this.isAssetPatch,
    required this.hasManifest,
    required this.patchEntries,
  });

  /// true 表示压缩包不含 manifest.json 且包含图片/贴图/数据等资源文件（属于纯覆盖补丁）
  final bool isAssetPatch;

  /// 是否检测到标准 SMAPI manifest.json
  final bool hasManifest;

  /// 补丁包内可覆盖的资源文件清单
  final List<PatchZipEntry> patchEntries;
}

/// 单条文件覆盖映射：补丁包内条目 -> 目标 MOD 内部相对路径
class PatchFileMapping {
  const PatchFileMapping({
    required this.zipEntryPath,
    required this.fileName,
    required this.targetRelPath,
    required this.exactSubpathMatch,
  });

  final String zipEntryPath;
  final String fileName;
  final String targetRelPath;

  /// 是否连同子目录路径（如 `assets/Robin.png`）完全一致
  final bool exactSubpathMatch;

  Map<String, dynamic> toJson() => {
        'zipEntry': zipEntryPath,
        'targetRelPath': targetRelPath,
      };
}

/// 单个本地已安装 MOD 匹配候选（按精准度得分从高到低排序）
class PatchTargetCandidate {
  const PatchTargetCandidate({
    required this.modFolderName,
    required this.modDisplayName,
    required this.modNexusId,
    required this.enabled,
    required this.score,
    required this.mappings,
    required this.ambiguousChoices,
  });

  final String modFolderName;
  final String modDisplayName;
  final int modNexusId;
  final bool enabled;
  final int score;

  /// 推荐的默认覆盖路径映射列表
  final List<PatchFileMapping> mappings;

  /// 若某个文件在同一 MOD 内存在多个同名路径（如季节子目录），记录所有可选路径便于用户核对
  final Map<String, List<String>> ambiguousChoices;
}

/// 纯资源覆盖补丁（无 manifest.json，如单张替换立绘/去纹身图/贴图补丁）智能识别与一键覆写服务
class AssetPatchService {
  static const Set<String> _ignoredFileNames = {
    '.ds_store',
    'thumbs.db',
    'desktop.ini',
    'readme.txt',
    'readme.md',
  };

  static const Set<String> _resourceExtensions = {
    '.png',
    '.xnb',
    '.json',
    '.tmx',
    '.tbin',
    '.wav',
    '.ogg',
    '.xwb',
    '.xsb',
  };

  static const Set<String> _meaningfulAssetDirs = {
    'assets',
    'portraits',
    'characters',
    'loosesprites',
    'maps',
    'data',
    'content',
    'buildings',
    'terrainfeatures',
    'tilesheets',
    'i18n',
  };

  /// 第一步：毫秒级预检 `.zip` 压缩包，判断是标准 SMAPI 模组还是纯资源覆盖补丁
  static Future<ZipPatchInspection> inspectZipArchive(String zipPath) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      return const ZipPatchInspection(
        isAssetPatch: false,
        hasManifest: false,
        patchEntries: [],
      );
    }
    try {
      final bytes = await file.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      return inspectArchiveEntries(
        archive
            .where((e) => e.isFile)
            .map((e) => (path: e.name, size: e.size))
            .toList(),
      );
    } catch (_) {
      // 非标准 .zip（例如特殊格式）交由原有流程提示处理
      return const ZipPatchInspection(
        isAssetPatch: false,
        hasManifest: false,
        patchEntries: [],
      );
    }
  }

  /// 对外可单元测试的纯逻辑压缩包结构分类器
  @visibleForTesting
  static ZipPatchInspection inspectArchiveEntries(
    List<({String path, int size})> rawFiles,
  ) {
    final validFiles = <({String raw, String clean, int size})>[];

    for (final item in rawFiles) {
      final clean = item.path
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '')
          .trim();
      if (clean.isEmpty || clean.contains('..')) continue;
      final lower = clean.toLowerCase();
      if (lower.startsWith('__macosx/') || lower.contains('/__macosx/')) {
        continue;
      }
      final base = p.posix.basename(clean).toLowerCase();
      if (base.isEmpty || _ignoredFileNames.contains(base)) continue;

      // 只要任意层级存在 manifest.json，即属于标准 SMAPI 模组包
      if (base == 'manifest.json') {
        return const ZipPatchInspection(
          isAssetPatch: false,
          hasManifest: true,
          patchEntries: [],
        );
      }

      // 存在 .dll 说明是代码模组或特殊结构，不误判为图片覆盖补丁
      if (base.endsWith('.dll')) {
        return const ZipPatchInspection(
          isAssetPatch: false,
          hasManifest: false,
          patchEntries: [],
        );
      }

      validFiles.add((raw: item.path, clean: clean, size: item.size));
    }

    if (validFiles.isEmpty) {
      return const ZipPatchInspection(
        isAssetPatch: false,
        hasManifest: false,
        patchEntries: [],
      );
    }

    // 检查是否全部文件都在同一个外层包裹文件夹下（且该外层名不是 assets/portraits 等真实资源子目录）
    String? commonWrapperDir;
    final firstParts = validFiles.first.clean.split('/');
    if (firstParts.length >= 2) {
      final candidateDir = firstParts.first;
      final allUnderSame = validFiles.every(
        (f) => f.clean.startsWith('$candidateDir/'),
      );
      if (allUnderSame &&
          !_meaningfulAssetDirs.contains(candidateDir.toLowerCase())) {
        commonWrapperDir = candidateDir;
      }
    }

    final patchEntries = <PatchZipEntry>[];
    for (final f in validFiles) {
      final base = p.posix.basename(f.clean);
      final ext = p.posix.extension(base).toLowerCase();
      if (!_resourceExtensions.contains(ext)) continue;

      final rel = commonWrapperDir != null
          ? f.clean.substring(commonWrapperDir.length + 1)
          : f.clean;
      patchEntries.add(
        PatchZipEntry(
          rawEntryPath: f.raw,
          normalizedRelPath: rel,
          fileName: base,
          sizeBytes: f.size,
        ),
      );
    }

    return ZipPatchInspection(
      isAssetPatch: patchEntries.isNotEmpty,
      hasManifest: false,
      patchEntries: patchEntries,
    );
  }

  /// 第二步：在当前设备的 Mods 目录中反查所有包含同名原文件的已安装 MOD 并智能打分排序
  static Future<List<PatchTargetCandidate>> findMatchingInstalledMods({
    required ZipPatchInspection inspection,
    required String patchModName,
    required String modsDir,
    bool useAndroidShizuku = false,
  }) async {
    if (!inspection.isAssetPatch || inspection.patchEntries.isEmpty) {
      return const [];
    }

    final uniqueLowerNames = inspection.patchEntries
        .map((e) => e.fileName.toLowerCase())
        .toSet()
        .toList();

    List<Map<String, dynamic>> rawMods;
    if (Platform.isAndroid && useAndroidShizuku) {
      rawMods = await AndroidStorageService.shizukuFindPatchMatches(
        modsDir: modsDir,
        fileNames: uniqueLowerNames,
      );
    } else {
      rawMods = await _scanLocalModsForPatchMatches(
        modsDir: modsDir,
        targetLowerFileNames: uniqueLowerNames.toSet(),
      );
    }

    return rankCandidates(
      rawModMatches: rawMods,
      patchEntries: inspection.patchEntries,
      patchModName: patchModName,
    );
  }

  /// 纯算法候选排序与精确路径映射（跨端共用、可独立单元测试）
  @visibleForTesting
  static List<PatchTargetCandidate> rankCandidates({
    required List<Map<String, dynamic>> rawModMatches,
    required List<PatchZipEntry> patchEntries,
    required String patchModName,
  }) {
    final patchKeywords = _extractKeywords(patchModName);
    final candidates = <PatchTargetCandidate>[];

    for (final raw in rawModMatches) {
      final folderName = (raw['folderName'] ?? '').toString();
      final displayName = (raw['name'] ?? folderName).toString();
      final nexusId = int.tryParse(raw['nexusId']?.toString() ?? '') ?? 0;
      final enabled = raw['enabled'] != false;
      final matchedPathsRaw = raw['matchedPaths'] as List<dynamic>? ?? const [];
      final matchedPaths = matchedPathsRaw
          .map((e) => e.toString().replaceAll('\\', '/'))
          .where((e) => e.isNotEmpty)
          .toList();
      if (folderName.isEmpty || matchedPaths.isEmpty) continue;

      // 按小写文件名索引该 MOD 内的全部命中相对路径
      final byLowerFileName = <String, List<String>>{};
      for (final rel in matchedPaths) {
        final baseLower = p.posix.basename(rel).toLowerCase();
        byLowerFileName.putIfAbsent(baseLower, () => <String>[]).add(rel);
      }

      final mappings = <PatchFileMapping>[];
      final ambiguous = <String, List<String>>{};
      int score = enabled ? 20 : 0;

      for (final entry in patchEntries) {
        final lowerName = entry.fileName.toLowerCase();
        final pathsInMod = byLowerFileName[lowerName];
        if (pathsInMod == null || pathsInMod.isEmpty) continue;

        final entryRelLower = entry.normalizedRelPath.toLowerCase();
        // 优先查找完整相对子路径一致的项（例如补丁也是 assets/Robin.png）
        String? exactMatch;
        for (final candPath in pathsInMod) {
          final candLower = candPath.toLowerCase();
          if (candLower == entryRelLower ||
              (entryRelLower.contains('/') &&
                  candLower.endsWith('/$entryRelLower'))) {
            exactMatch = candPath;
            break;
          }
        }

        if (exactMatch != null) {
          score += 100;
          mappings.add(
            PatchFileMapping(
              zipEntryPath: entry.rawEntryPath,
              fileName: entry.fileName,
              targetRelPath: exactMatch,
              exactSubpathMatch: true,
            ),
          );
        } else {
          // 多个同名路径时，优先选择路径更浅、最接近默认目录（如 assets/Robin.png 而非深层季节变体）的项
          final sortedPaths = List<String>.from(pathsInMod)
            ..sort((a, b) {
              final depthCmp =
                  a.split('/').length.compareTo(b.split('/').length);
              if (depthCmp != 0) return depthCmp;
              return a.length.compareTo(b.length);
            });
          final chosen = sortedPaths.first;
          score += 40;
          mappings.add(
            PatchFileMapping(
              zipEntryPath: entry.rawEntryPath,
              fileName: entry.fileName,
              targetRelPath: chosen,
              exactSubpathMatch: false,
            ),
          );
          if (sortedPaths.length > 1) {
            ambiguous[entry.rawEntryPath] = sortedPaths;
          }
        }
      }

      if (mappings.isEmpty) continue;

      // 补丁内全部文件都 100% 在该 MOD 中命中，大幅加分
      if (mappings.length == patchEntries.length) {
        score += 60;
      }

      // 补丁名称与目标 MOD 名称/文件夹名关键词重叠（例如都含 Anime / Skimpy / Portraits）大幅加分
      final modTokens = _extractKeywords('$displayName $folderName');
      for (final kw in patchKeywords) {
        if (modTokens.contains(kw)) {
          score += 35;
        }
      }

      candidates.add(
        PatchTargetCandidate(
          modFolderName: folderName,
          modDisplayName: displayName,
          modNexusId: nexusId,
          enabled: enabled,
          score: score,
          mappings: mappings,
          ambiguousChoices: ambiguous,
        ),
      );
    }

    candidates.sort((a, b) {
      if (b.score != a.score) return b.score.compareTo(a.score);
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.modDisplayName.compareTo(b.modDisplayName);
    });
    return candidates;
  }

  /// 第三步：执行精确覆盖替换（Windows 直接覆写目标 MOD 文件；Android 走 Shizuku 免 Root 穿透覆写）
  static Future<int> applyPatchToTargetMod({
    required String modsDir,
    required String zipPath,
    required String targetModFolder,
    required List<PatchFileMapping> mappings,
    bool useAndroidShizuku = false,
  }) async {
    if (mappings.isEmpty) return 0;

    if (Platform.isAndroid && useAndroidShizuku) {
      return AndroidStorageService.shizukuApplyPatchZip(
        modsDir: modsDir,
        zipPath: zipPath,
        targetModFolder: targetModFolder,
        mappings: mappings.map((m) => m.toJson()).toList(),
      );
    }

    // Windows / 普通本地目录精确覆盖写入
    final modRoot = Directory(p.join(modsDir, targetModFolder));
    if (!await modRoot.exists()) {
      throw Exception('目标 MOD 目录不存在：${modRoot.path}');
    }
    final zipFile = File(zipPath);
    if (!await zipFile.exists()) {
      throw Exception('补丁压缩包不存在：$zipPath');
    }

    final bytes = await zipFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final entryByCleanPath = <String, ArchiveFile>{};
    for (final e in archive) {
      if (!e.isFile) continue;
      final clean = e.name.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      entryByCleanPath[clean] = e;
    }

    final canonicalRoot = p.canonicalize(modRoot.path);
    int replacedCount = 0;

    for (final mapping in mappings) {
      final cleanZip = mapping.zipEntryPath
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      final archiveFile = entryByCleanPath[cleanZip];
      if (archiveFile == null) continue;

      final outPath = p.canonicalize(
        p.join(canonicalRoot, mapping.targetRelPath),
      );
      if (!p.isWithin(canonicalRoot, outPath)) {
        continue;
      }
      final outFile = File(outPath);
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(archiveFile.content as List<int>, flush: true);
      replacedCount++;
    }
    return replacedCount;
  }

  /// Windows / 本地目录递归反查各已装 MOD 中命中的同名文件相对路径
  static Future<List<Map<String, dynamic>>> _scanLocalModsForPatchMatches({
    required String modsDir,
    required Set<String> targetLowerFileNames,
  }) async {
    final root = Directory(modsDir);
    if (!await root.exists()) return const [];
    final results = <Map<String, dynamic>>[];

    try {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final folderName = p.basename(entity.path);
        final enabled = !folderName.startsWith('.');
        final matchedPaths = <String>[];
        Map<String, dynamic>? manifest;

        await _walkModDir(
          modRoot: entity,
          current: entity,
          depth: 0,
          targetLowerFileNames: targetLowerFileNames,
          matchedPaths: matchedPaths,
          onManifest: (m) => manifest ??= m,
        );

        if (matchedPaths.isEmpty) continue;
        results.add({
          'folderName': folderName,
          'name': manifest?['Name']?.toString() ??
              (enabled ? folderName : folderName.substring(1)),
          'nexusId': _extractNexusId(manifest),
          'enabled': enabled,
          'matchedPaths': matchedPaths,
        });
      }
    } catch (_) {}
    return results;
  }

  static Future<void> _walkModDir({
    required Directory modRoot,
    required Directory current,
    required int depth,
    required Set<String> targetLowerFileNames,
    required List<String> matchedPaths,
    required void Function(Map<String, dynamic>) onManifest,
  }) async {
    if (depth > 6) return;
    try {
      await for (final item in current.list(followLinks: false)) {
        if (item is Directory) {
          await _walkModDir(
            modRoot: modRoot,
            current: item,
            depth: depth + 1,
            targetLowerFileNames: targetLowerFileNames,
            matchedPaths: matchedPaths,
            onManifest: onManifest,
          );
        } else if (item is File) {
          final baseLower = p.basename(item.path).toLowerCase();
          if (baseLower == 'manifest.json' && depth <= 1) {
            final parsed = await _tryParseManifest(item);
            if (parsed != null) onManifest(parsed);
          }
          if (targetLowerFileNames.contains(baseLower)) {
            final rel = p
                .relative(item.path, from: modRoot.path)
                .replaceAll('\\', '/');
            matchedPaths.add(rel);
          }
        }
      }
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> _tryParseManifest(File file) async {
    try {
      var raw = await file.readAsString();
      if (raw.startsWith('\uFEFF')) raw = raw.substring(1);
      raw = raw.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
      raw = raw.replaceAll(RegExp(r',(\s*[}\]])'), r'$1');
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  static int _extractNexusId(Map<String, dynamic>? manifest) {
    if (manifest == null) return 0;
    final keys = manifest['UpdateKeys'];
    if (keys is! List) return 0;
    final reg = RegExp(r'nexus\s*:\s*(\d+)', caseSensitive: false);
    for (final k in keys) {
      final m = reg.firstMatch(k.toString());
      if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    }
    return 0;
  }

  static Set<String> _extractKeywords(String raw) {
    const stop = {
      'the', 'for', 'and', 'with', 'without', 'mod', 'mods', 'stardew',
      'valley', 'patch', 'fix', 'update', 'version', 'pack', 'new', 'old',
      'cp', 'at', 'fs', 'ja', 'smapi', 'non',
    };
    final tokens = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.length >= 3 && !stop.contains(t))
        .toSet();
    return tokens;
  }
}
