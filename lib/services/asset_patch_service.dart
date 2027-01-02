import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'android_storage_service.dart';
import 'mod_export_service.dart';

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
    this.isPortraiturePack = false,
    this.isXnbGameContentPatch = false,
  });

  /// true 表示压缩包不含 manifest.json 且包含图片/贴图/数据等资源文件（属于纯覆盖补丁或 Portraiture 肖像包）
  final bool isAssetPatch;

  /// 是否检测到标准 SMAPI manifest.json
  final bool hasManifest;

  /// 补丁包内可覆盖的资源文件清单
  final List<PatchZipEntry> patchEntries;

  /// true 表示该无 manifest.json 的纯 PNG 压缩包含有多位星露谷 NPC 角色肖像（典型 Portraiture #999 高清立绘包，应装入 Portraiture/Portraits/<子目录>/）
  final bool isPortraiturePack;

  /// true 表示该压缩包主体为 .xnb 原版游戏 Content 替换文件（不能直接放入 Mods 根目录）
  final bool isXnbGameContentPatch;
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

/// 暂存目录内解析出的单个标准 SMAPI 子包信息（用于检测同 UniqueID 的覆盖汉化/更新包）
class StagingModPackage {
  const StagingModPackage({
    required this.modRootRelPath,
    required this.folderName,
    required this.modName,
    required this.uniqueId,
    required this.version,
    required this.fileRelPaths,
    required this.hasChineseFiles,
  });

  /// 相对 stagingDir 的子目录路径（根目录本身时为空字符串）
  final String modRootRelPath;
  final String folderName;
  final String modName;
  final String uniqueId;
  final String version;

  /// 该子包内部全部文件相对 modRoot 的相对路径（例如 `manifest.json`, `i18n/zh.json`）
  final List<String> fileRelPaths;
  final bool hasChineseFiles;
}

/// 纯资源覆盖补丁（无 manifest.json，如单张替换立绘/去纹身图/贴图补丁）智能识别与一键覆写服务
class AssetPatchService {
  static const Set<String> _ignoredFileNames = {
    '.ds_store',
    'thumbs.db',
    'desktop.ini',
    'readme.txt',
    'readme.md',
    'license.txt',
    'license.md',
    'changelog.txt',
    'changelog.md',
  };

  /// 非游戏资源的常见说明文档、网页快捷方式、预览图（不干扰纯补丁检测与剥壳）
  static const Set<String> _ignoredPreviewAndDocExtensions = {
    '.md',
    '.url',
    '.lnk',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
    '.pdf',
    '.doc',
    '.docx',
  };

  static final RegExp _ignoredDocTxtReg = RegExp(
    r'(readme|说明|必看|教程|安装|注意事项|credit|license|changelog|notice|info)',
    caseSensitive: false,
  );

  static const Set<String> _resourceExtensions = {
    '.png',
    '.xnb',
    '.json',
    '.tmx',
    '.tbin',
    '.tsx',
    '.wav',
    '.ogg',
    '.xwb',
    '.xsb',
    '.yaml',
    '.yml',
    '.xml',
    '.csv',
    '.fnt',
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

  /// 星露谷原版主要 NPC 英文角色名（用于精准识别 Portraiture #999 专用的无 manifest.json 高清纯 PNG 立绘肖像包）
  static const Set<String> _stardewNpcPortraitNames = {
    'abigail',
    'alex',
    'birdie',
    'bouncer',
    'caroline',
    'clint',
    'demetrius',
    'dwarf',
    'elliott',
    'emily',
    'evelyn',
    'fizz',
    'george',
    'gil',
    'governor',
    'grandpa',
    'gunther',
    'gus',
    'haley',
    'harvey',
    'henchman',
    'jas',
    'jodi',
    'kent',
    'krobus',
    'leah',
    'leo',
    'lewis',
    'linus',
    'marlon',
    'marnie',
    'maru',
    'morris',
    'mrqi',
    'pam',
    'penny',
    'pierre',
    'professor snail',
    'robin',
    'sam',
    'sandy',
    'sebastian',
    'shane',
    'vincent',
    'willy',
    'wizard',
  };

  /// 全格式统一解包到暂存目录：
  /// 完整支持 `.zip`、`.rar`（含 RAR4 & RAR5）、`.7z`！
  /// - `.zip` 优先使用纯 Dart ZipDecoder 秒解；
  /// - `.rar` / `.7z` 或非标准包：Android 走主进程 7-Zip-JBinding 原生引擎，Windows 走系统原生 `tar.exe`（自动兜底本机 7z/UnRAR）。
  /// 调用方负责在使用完后通过 `stagingDir.delete(recursive: true)` 清理暂存目录。
  static Future<Directory> extractArchiveToStagingDir(
    String archivePath,
  ) async {
    final file = File(archivePath);
    if (!await file.exists()) {
      throw Exception('找不到压缩包文件：$archivePath');
    }

    // Android 端严禁把暂存目录建在 file.parent.path！
    // 因为通过「导入本地包」(FilePicker) 选中的外部压缩包会被系统拷贝到 App 内部私有沙盒
    // `/data/user/0/<pkg>/cache/file_picker/`，Shizuku (UID 2000) 受 SELinux 隔离完全无法读取！
    // 统一落到外部存储共享暂存目录 `/storage/emulated/0/Android/data/<pkg>/files/StardewNW_Staging/`，
    // 确保 App 主进程与 Shizuku 进程 100% 无障碍互通。
    Directory stagingParent;
    if (Platform.isAndroid) {
      final extDir = await getExternalStorageDirectory();
      if (extDir != null) {
        stagingParent = Directory(p.join(extDir.path, 'StardewNW_Staging'));
      } else {
        stagingParent = file.parent;
      }
    } else {
      stagingParent = file.parent;
    }
    if (!await stagingParent.exists()) {
      await stagingParent.create(recursive: true);
    }

    final stagingDir = Directory(
      p.join(
        stagingParent.path,
        'unpack_${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    if (await stagingDir.exists()) {
      await stagingDir.delete(recursive: true);
    }
    await stagingDir.create(recursive: true);

    final lowerPath = archivePath.toLowerCase();
    // 通过文件头魔数识别真实压缩包格式（彻底解决新版 N 网 CDN 无扩展名 UUID 文件跳错解包引擎的问题！）
    final detectedExt = await ModExportService.detectArchiveExtensionFromFile(
      archivePath,
      fallbackName: archivePath,
    );
    bool extracted = false;
    String? lastError;

    // 1. 只要文件头魔数是 ZIP（PK\x03\x04）或后缀为 .zip，优先走纯 Dart ZipDecoder 秒解
    if (detectedExt == '.zip' || lowerPath.endsWith('.zip')) {
      try {
        final count = await _extractZipWithDart(file, stagingDir);
        if (count > 0) extracted = true;
      } catch (e) {
        lastError = e.toString();
      }
    }

    // 2. .rar / .7z / 或 Dart ZipDecoder 失败（例如伪装 .zip 实际为 rar）：走双端全格式原生引擎
    if (!extracted) {
      if (Platform.isAndroid) {
        try {
          final count = await AndroidStorageService.extractArchiveToDir(
            archivePath: archivePath,
            outputDir: stagingDir.path,
          );
          if (count > 0) extracted = true;
        } catch (e) {
          lastError = e.toString();
        }
      } else if (Platform.isWindows) {
        final winRes = await _extractOnWindowsWithSystemTools(
          archivePath: archivePath,
          outputDir: stagingDir.path,
        );
        if (winRes.success) {
          extracted = true;
        } else {
          lastError = winRes.error;
        }
      }
    }

    // 3. 核验是否真的解压出了有效文件（绝不静默返回 0 个文件误导用户）
    final fileCount = await _countFilesRecursive(stagingDir);
    if (!extracted || fileCount == 0) {
      try {
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
      } catch (_) {}
      final ext = p.extension(archivePath).toLowerCase();
      final detail = (lastError != null && lastError.isNotEmpty)
          ? '\n原因：$lastError'
          : '';
      throw Exception(
        '无法解压该压缩包（${ext.isEmpty ? '未知格式' : ext}），请确认文件未损坏或未加密。$detail',
      );
    }

    return stagingDir;
  }

  static Future<int> _extractZipWithDart(File zipFile, Directory outDir) async {
    final bytes = await zipFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    if (archive.isEmpty) return 0;

    final canonicalOut = p.canonicalize(outDir.path);
    int count = 0;
    for (final entry in archive) {
      final clean =
          entry.name.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      if (clean.isEmpty || clean.contains('..')) continue;
      final outPath = p.canonicalize(p.join(canonicalOut, clean));
      if (!p.isWithin(canonicalOut, outPath) && outPath != canonicalOut) {
        continue;
      }
      if (entry.isFile) {
        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
        count++;
      } else {
        await Directory(outPath).create(recursive: true);
      }
    }
    return count;
  }

  static Future<({bool success, String? error})>
      _extractOnWindowsWithSystemTools({
    required String archivePath,
    required String outputDir,
  }) async {
    String? lastErr;

    // 优先 1：Windows 10/11 原生 tar.exe（bsdtar/libarchive 3.8+ 原生支持 .rar[含RAR5]、.7z、.zip）
    try {
      final r = await Process.run(
        'tar.exe',
        ['-xf', archivePath, '-C', outputDir],
      );
      if (r.exitCode == 0 && await _countFilesRecursive(Directory(outputDir)) > 0) {
        return (success: true, error: null);
      }
      lastErr = (r.stderr ?? r.stdout).toString().trim();
    } catch (e) {
      lastErr = e.toString();
    }

    // 优先 2：本机常见 7-Zip 安装路径兜底
    const sevenZipPaths = [
      r'C:\Program Files\7-Zip\7z.exe',
      r'C:\Program Files (x86)\7-Zip\7z.exe',
      '7z.exe',
    ];
    for (final exe in sevenZipPaths) {
      if (exe.contains(r'\') && !File(exe).existsSync()) continue;
      try {
        final r = await Process.run(
          exe,
          ['x', archivePath, '-o$outputDir', '-y'],
        );
        if (r.exitCode == 0 &&
            await _countFilesRecursive(Directory(outputDir)) > 0) {
          return (success: true, error: null);
        }
      } catch (_) {}
    }

    // 优先 3：本机常见 WinRAR / UnRAR 路径兜底
    const unrarPaths = [
      r'C:\Program Files\WinRAR\UnRAR.exe',
      r'C:\Program Files (x86)\WinRAR\UnRAR.exe',
      'unrar.exe',
    ];
    for (final exe in unrarPaths) {
      if (exe.contains(r'\') && !File(exe).existsSync()) continue;
      try {
        final r = await Process.run(
          exe,
          ['x', '-o+', '-y', archivePath, '$outputDir\\'],
        );
        if (r.exitCode == 0 &&
            await _countFilesRecursive(Directory(outputDir)) > 0) {
          return (success: true, error: null);
        }
      } catch (_) {}
    }

    return (
      success: false,
      error: lastErr.isNotEmpty
          ? lastErr
          : '当前 Windows 系统的 tar.exe 暂不支持该格式，建议安装 7-Zip 或升级 Windows 后重试',
    );
  }

  static Future<int> _countFilesRecursive(Directory dir) async {
    if (!await dir.exists()) return 0;
    int count = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) count++;
    }
    return count;
  }

  /// 对已解包好的暂存目录执行结构预检（完全格式无关：.zip / .rar / .7z 通用！）
  static Future<ZipPatchInspection> inspectStagingDir(
    Directory stagingDir,
  ) async {
    if (!await stagingDir.exists()) {
      return const ZipPatchInspection(
        isAssetPatch: false,
        hasManifest: false,
        patchEntries: [],
      );
    }
    final rawFiles = <({String path, int size})>[];
    await for (final entity
        in stagingDir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final rel = p
          .relative(entity.path, from: stagingDir.path)
          .replaceAll('\\', '/');
      final size = await entity.length();
      rawFiles.add((path: rel, size: size));
    }
    return inspectArchiveEntries(rawFiles);
  }

  /// 第一步（保留向后兼容）：毫秒级预检 `.zip` 压缩包，判断是标准 SMAPI 模组还是纯资源覆盖补丁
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
      final baseExt = p.posix.extension(base);
      if (_ignoredPreviewAndDocExtensions.contains(baseExt)) continue;
      if (baseExt == '.txt' && _ignoredDocTxtReg.hasMatch(base)) continue;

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

    // 剥离多层无效外层包裹外壳（例如 `汉化包/原MOD目录/i18n/zh.json` 剥离到 `i18n/zh.json`）
    var strippedPaths = validFiles.map((f) => f.clean).toList();
    for (int round = 0; round < 3; round++) {
      final firstParts = strippedPaths.first.split('/');
      if (firstParts.length < 2) break;
      final candidateDir = firstParts.first;
      if (_meaningfulAssetDirs.contains(candidateDir.toLowerCase())) break;
      final allUnderSame =
          strippedPaths.every((path) => path.startsWith('$candidateDir/'));
      if (!allUnderSame) break;
      strippedPaths = strippedPaths
          .map((path) => path.substring(candidateDir.length + 1))
          .toList();
    }

    final patchEntries = <PatchZipEntry>[];
    int pngCount = 0;
    int xnbCount = 0;
    final matchedNpcPortraits = <String>{};
    for (int i = 0; i < validFiles.length; i++) {
      final f = validFiles[i];
      final rel = strippedPaths[i];
      final base = p.posix.basename(rel);
      final ext = p.posix.extension(base).toLowerCase();
      if (!_resourceExtensions.contains(ext)) continue;

      if (ext == '.png') {
        pngCount++;
        final stem = p.posix
            .basenameWithoutExtension(base)
            .toLowerCase()
            .replaceFirst(RegExp(r'_(?:beach|winter|summer|spring|fall|flower|wedding|festival|sp|su|fa|wi|hd).*$'), '')
            .replaceAll(RegExp(r'[^a-z]'), '');
        if (_stardewNpcPortraitNames.contains(stem)) {
          matchedNpcPortraits.add(stem);
        }
      } else if (ext == '.xnb') {
        xnbCount++;
      }

      patchEntries.add(
        PatchZipEntry(
          rawEntryPath: f.raw,
          normalizedRelPath: rel,
          fileName: base,
          sizeBytes: f.size,
        ),
      );
    }

    // 判定是否为 Portraiture (#999) 专用高清纯 PNG 肖像包（含 >= 3 位星露谷 NPC 肖像 PNG 且主体为 PNG）
    final isPortraiturePack = patchEntries.isNotEmpty &&
        xnbCount == 0 &&
        pngCount >= 3 &&
        matchedNpcPortraits.length >= 3 &&
        pngCount >= (patchEntries.length * 0.7);
    final isXnbPatch = patchEntries.isNotEmpty && xnbCount == patchEntries.length;

    return ZipPatchInspection(
      isAssetPatch: patchEntries.isNotEmpty,
      hasManifest: false,
      patchEntries: patchEntries,
      isPortraiturePack: isPortraiturePack,
      isXnbGameContentPatch: isXnbPatch,
    );
  }

  /// 为 Portraiture (#999) 高清纯 PNG 立绘包构造精准安装映射：
  /// 统一写入 `Portraits/<安全立绘包名>/<相对路径>`（剥离多余的 Portraits/ 前缀，避免套娃 Portraits/Portraits/...）。
  static List<PatchFileMapping> buildPortraitureInstallMappings({
    required ZipPatchInspection inspection,
    required String packFolderName,
  }) {
    final safePack = packFolderName
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final folder = safePack.isNotEmpty ? safePack : 'CustomPortraits';
    return inspection.patchEntries.map((e) {
      var rel = e.normalizedRelPath
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      if (rel.toLowerCase().startsWith('portraits/')) {
        rel = rel.substring('portraits/'.length);
      }
      return PatchFileMapping(
        zipEntryPath: e.rawEntryPath,
        fileName: e.fileName,
        targetRelPath: 'Portraits/$folder/$rel',
        exactSubpathMatch: true,
      );
    }).toList();
  }

  /// 扫描暂存目录中所有包含 `manifest.json` 的子 MOD 包（供同 UniqueID 覆写式汉化/覆盖更新检测）
  static Future<List<StagingModPackage>> inspectStagingModPackages(
    Directory stagingDir,
  ) async {
    if (!await stagingDir.exists()) return const [];
    final packages = <StagingModPackage>[];
    final canonicalStaging = p.canonicalize(stagingDir.path);

    Future<void> findRoots(Directory dir, int depth) async {
      if (depth > 5) return;
      File? manifestFile;
      final directManifest = File(p.join(dir.path, 'manifest.json'));
      if (await directManifest.exists()) {
        manifestFile = directManifest;
      } else {
        await for (final child in dir.list(followLinks: false)) {
          if (child is File &&
              p.basename(child.path).toLowerCase() == 'manifest.json') {
            manifestFile = child;
            break;
          }
        }
      }
      if (manifestFile != null) {
        final parsed = await _tryParseManifest(manifestFile);
        final uid = (parsed?['UniqueID'] ?? '').toString().trim();
        final modName = (parsed?['Name'] ?? '').toString().trim();
        final version = (parsed?['Version'] ?? '').toString().trim();
        final relPaths = <String>[];
        bool hasZh = false;

        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final rel =
              p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
          final lower = rel.toLowerCase();
          if (lower.startsWith('__macosx/') || lower.contains('/__macosx/')) {
            continue;
          }
          final baseLower = p.posix.basename(lower);
          if (_ignoredFileNames.contains(baseLower)) continue;
          relPaths.add(rel);
          if (_isZhI18nFileName(baseLower)) {
            hasZh = true;
          }
        }

        final isRoot = p.canonicalize(dir.path) == canonicalStaging;
        final rootRel = isRoot
            ? ''
            : p.relative(dir.path, from: stagingDir.path).replaceAll('\\', '/');
        packages.add(
          StagingModPackage(
            modRootRelPath: rootRel,
            folderName: isRoot ? '' : p.basename(dir.path),
            modName: modName.isNotEmpty
                ? modName
                : (isRoot ? '' : p.basename(dir.path)),
            uniqueId: uid,
            version: version,
            fileRelPaths: relPaths,
            hasChineseFiles: hasZh,
          ),
        );
        return;
      }
      await for (final child in dir.list(followLinks: false)) {
        if (child is Directory) {
          final lower = p.basename(child.path).toLowerCase();
          if (lower == '__macosx' || lower.startsWith('.')) continue;
          await findRoots(child, depth + 1);
        }
      }
    }

    await findRoots(stagingDir, 0);
    return packages;
  }

  /// 将暂存目录中的同 UniqueID 覆盖包/汉化包合并覆写进目标已安装 MOD 文件夹（支持嵌套子组件精准覆写，双端通用，绝不产生重复 UniqueID 冲突）
  /// 当 [preserveManifest] 为 true 时跳过覆盖包中的 manifest.json，避免旧版覆盖式汉化包把原主 MOD 的新版本号覆写倒退。
  static Future<int> mergeModPackageIntoExisting({
    required String modsDir,
    required Directory stagingDir,
    required StagingModPackage pkg,
    required String targetModFolder,
    String targetSubdir = '',
    bool preserveManifest = false,
    bool useAndroidShizuku = false,
  }) async {
    final cleanSubdir = targetSubdir
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    final filteredPaths = preserveManifest
        ? pkg.fileRelPaths
            .where((rel) => rel.toLowerCase() != 'manifest.json')
            .toList()
        : pkg.fileRelPaths;
    final effectivePaths =
        filteredPaths.isNotEmpty ? filteredPaths : pkg.fileRelPaths;
    final mappings = effectivePaths.map((rel) {
      final zipEntry =
          pkg.modRootRelPath.isEmpty ? rel : '${pkg.modRootRelPath}/$rel';
      final dstRel = cleanSubdir.isEmpty ? rel : '$cleanSubdir/$rel';
      return PatchFileMapping(
        zipEntryPath: zipEntry,
        fileName: p.posix.basename(rel),
        targetRelPath: dstRel,
        exactSubpathMatch: true,
      );
    }).toList();

    return applyPatchFromStagingDir(
      modsDir: modsDir,
      stagingDir: stagingDir,
      targetModFolder: targetModFolder,
      mappings: mappings,
      useAndroidShizuku: useAndroidShizuku,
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
        .toSet();

    // 特别增强：若纯补丁包包含 SMAPI 中文语言文件（如 i18n/zh.json），
    // 原 MOD 缺汉化时目录里只有 default.json / en.json，还没有 zh.json！
    // 因此同步检索包含 default.json / en.json 的本地已装 MOD 作为注入候选。
    final hasZhJsonPatch = uniqueLowerNames.any(_isZhI18nFileName);
    if (hasZhJsonPatch) {
      uniqueLowerNames.add('default.json');
      uniqueLowerNames.add('en.json');
    }

    final searchList = uniqueLowerNames.toList();

    List<Map<String, dynamic>> rawMods;
    if (Platform.isAndroid && useAndroidShizuku) {
      rawMods = await AndroidStorageService.shizukuFindPatchMatches(
        modsDir: modsDir,
        fileNames: searchList,
      );
    } else {
      rawMods = await _scanLocalModsForPatchMatches(
        modsDir: modsDir,
        targetLowerFileNames: uniqueLowerNames,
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
        var pathsInMod = byLowerFileName[lowerName];

        // 若是新增型中文语言文件（如 zh.json）且目标 MOD 尚无 zh.json，
        // 则自动基于目标 MOD 已有的 i18n/default.json（或 en.json）目录推导注入路径 i18n/zh.json！
        if ((pathsInMod == null || pathsInMod.isEmpty) &&
            _isZhI18nFileName(lowerName)) {
          final anchorList =
              byLowerFileName['default.json'] ?? byLowerFileName['en.json'];
          if (anchorList != null && anchorList.isNotEmpty) {
            final sortedAnchors = List<String>.from(anchorList)
              ..sort((a, b) => a.split('/').length.compareTo(b.split('/').length));
            final derivedTargets = sortedAnchors.map((anchor) {
              final dir = p.posix.dirname(anchor);
              return (dir == '.' || dir.isEmpty)
                  ? entry.fileName
                  : '$dir/${entry.fileName}';
            }).toList();
            // 优先匹配尚未有中文文件的缺汉化 MOD（加高权重便于用户一眼选中）
            score += 75;
            mappings.add(
              PatchFileMapping(
                zipEntryPath: entry.rawEntryPath,
                fileName: entry.fileName,
                targetRelPath: derivedTargets.first,
                exactSubpathMatch: derivedTargets.first.toLowerCase() ==
                    entry.normalizedRelPath.toLowerCase(),
              ),
            );
            if (derivedTargets.length > 1) {
              ambiguous[entry.rawEntryPath] = derivedTargets;
            }
            continue;
          }
        }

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

  /// 第三步（推荐统一入口）：从已解包好的暂存目录执行精准覆盖替换（通吃 .zip / .rar / .7z）
  static Future<int> applyPatchFromStagingDir({
    required String modsDir,
    required Directory stagingDir,
    required String targetModFolder,
    required List<PatchFileMapping> mappings,
    bool useAndroidShizuku = false,
  }) async {
    if (mappings.isEmpty) return 0;

    if (Platform.isAndroid && useAndroidShizuku) {
      return AndroidStorageService.shizukuApplyPatchFromStagingDir(
        modsDir: modsDir,
        stagingDir: stagingDir.path,
        targetModFolder: targetModFolder,
        mappings: mappings.map((m) => m.toJson()).toList(),
      );
    }

    final modRoot = Directory(p.join(modsDir, targetModFolder));
    if (!await modRoot.exists()) {
      throw Exception('目标 MOD 目录不存在：${modRoot.path}');
    }
    final canonicalRoot = p.canonicalize(modRoot.path);
    final canonicalStaging = p.canonicalize(stagingDir.path);
    int replacedCount = 0;

    for (final mapping in mappings) {
      final srcRel = mapping.zipEntryPath
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      final srcPath = p.canonicalize(p.join(canonicalStaging, srcRel));
      if (!p.isWithin(canonicalStaging, srcPath)) continue;
      final srcFile = File(srcPath);
      if (!await srcFile.exists()) continue;

      final outPath = p.canonicalize(
        p.join(canonicalRoot, mapping.targetRelPath),
      );
      if (!p.isWithin(canonicalRoot, outPath)) continue;

      final outFile = File(outPath);
      await outFile.parent.create(recursive: true);
      await srcFile.copy(outFile.path);
      replacedCount++;
    }
    return replacedCount;
  }

  /// 第三步（兼容旧接口）：直接从 `.zip` 执行精确覆盖替换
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
    if (depth > 8) return;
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
      raw = raw.replaceAllMapped(RegExp(r',(\s*[}\]])'), (m) => m.group(1)!);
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

  static bool _isZhI18nFileName(String lowerBaseName) {
    return lowerBaseName == 'zh.json' ||
        lowerBaseName == 'zh-cn.json' ||
        lowerBaseName == 'zh_cn.json' ||
        lowerBaseName == 'zh-tw.json' ||
        lowerBaseName == 'zh_tw.json' ||
        lowerBaseName == 'zh-hk.json' ||
        lowerBaseName == 'zh_hk.json' ||
        lowerBaseName == 'zh-hans.json' ||
        lowerBaseName == 'zh_hans.json' ||
        lowerBaseName == 'zh-hant.json' ||
        lowerBaseName == 'zh_hant.json' ||
        lowerBaseName == 'cn.json' ||
        lowerBaseName == 'chs.json' ||
        lowerBaseName == 'cht.json' ||
        lowerBaseName == 'chinese.json';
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
