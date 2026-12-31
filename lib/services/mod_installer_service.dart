import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/mod_models.dart';
import 'nexus_api_service.dart';

/// 双模式下载与双端（Windows / Android SMAPI 手机版）安装服务
class ModInstallerService {
  final NexusApiService _api;

  ModInstallerService(this._api);

  /// 获取星露谷NW专属下载缓存目录
  Future<Directory> getDownloadDirectory() async {
    Directory baseDir;
    if (Platform.isAndroid) {
      baseDir = (await getExternalStorageDirectory()) ??
          await getApplicationDocumentsDirectory();
    } else {
      baseDir = (await getDownloadsDirectory()) ??
          await getApplicationDocumentsDirectory();
    }
    final target = Directory(p.join(baseDir.path, 'StardewNW_Downloads'));
    if (!await target.exists()) {
      await target.create(recursive: true);
    }
    return target;
  }

  /// 免费账号模式：在浏览器中打开 N 网对应文件的精准下载页
  Future<bool> openFreeDownloadPage(NexusMod mod, ModFile file) async {
    final url = Uri.parse(mod.fileDownloadPageUrl(file.fileId));
    return launchUrl(url, mode: LaunchMode.externalApplication);
  }

  /// Premium 会员模式：通过官方直链流式下载到本地，并回调实时进度（0.0 ~ 1.0）
  Future<File> downloadPremiumFile({
    required NexusMod mod,
    required ModFile file,
    required void Function(double progress) onProgress,
    CancelToken? cancelToken,
  }) async {
    final downloadUrl = await _api.fetchPremiumDownloadUrl(
      modId: mod.modId,
      fileId: file.fileId,
    );

    final dir = await getDownloadDirectory();
    final rawFileName = file.uri.isNotEmpty
        ? file.uri
        : '${mod.name}_${file.version}_${file.fileId}.zip';
    final safeName = rawFileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final savePath = p.join(dir.path, safeName);

    await _api.dio.download(
      downloadUrl,
      savePath,
      cancelToken: cancelToken,
      onReceiveProgress: (received, total) {
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      },
    );

    return File(savePath);
  }

  /// 将已下载的 `.zip` MOD 压缩包一键解压安装到指定的星露谷 `Mods` 目录
  /// 自动暂存解包 -> 递归识别全部 manifest.json -> 自动剥壳/防散包/兼容多 MOD 合集包，防 Zip Slip 路径穿越。
  Future<String> extractZipToModsDir({
    required String zipPath,
    required String modsDirPath,
  }) async {
    final zipFile = File(zipPath);
    if (!await zipFile.exists()) {
      throw Exception('找不到压缩包文件：$zipPath');
    }
    if (modsDirPath.trim().isEmpty) {
      throw Exception('尚未绑定星露谷 Mods 目录，请先在「我的 → 设置」中选择游戏 Mods 文件夹。');
    }
    final targetRoot = Directory(modsDirPath);
    if (!await targetRoot.exists()) {
      await targetRoot.create(recursive: true);
    }

    final bytes = await zipFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    if (archive.isEmpty) {
      throw Exception('压缩包内容为空或格式不受支持（目前支持 .zip 格式）。');
    }

    final staging = Directory(
      p.join(
        targetRoot.parent.path,
        '.stardewnw_staging_${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);

    int copiedCount = 0;
    try {
      final canonicalStaging = p.canonicalize(staging.path);
      for (final entry in archive) {
        final outPath = p.canonicalize(p.join(canonicalStaging, entry.name));
        if (!p.isWithin(canonicalStaging, outPath) &&
            outPath != canonicalStaging) {
          continue;
        }
        if (entry.isFile) {
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          await outFile.writeAsBytes(entry.content as List<int>);
        } else {
          await Directory(outPath).create(recursive: true);
        }
      }

      // 递归寻找所有包含 manifest.json 的真实 MOD 根目录
      final modRoots = <Directory>[];
      await _collectModRoots(staging, modRoots);

      final fallbackName = p
          .basenameWithoutExtension(zipPath)
          .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');

      if (modRoots.isNotEmpty) {
        for (final modDir in modRoots) {
          final folderName = p.canonicalize(modDir.path) == canonicalStaging
              ? (fallbackName.isEmpty ? 'InstalledMod' : fallbackName)
              : p.basename(modDir.path);
          copiedCount += await _copyDirRecursive(
            modDir,
            Directory(p.join(targetRoot.path, folderName)),
          );
        }
      } else {
        final topEntries = await staging.list().toList();
        if (topEntries.length == 1 && topEntries.first is Directory) {
          final singleDir = topEntries.first as Directory;
          copiedCount += await _copyDirRecursive(
            singleDir,
            Directory(p.join(targetRoot.path, p.basename(singleDir.path))),
          );
        } else {
          copiedCount += await _copyDirRecursive(
            staging,
            Directory(
              p.join(
                targetRoot.path,
                fallbackName.isEmpty ? 'InstalledMod' : fallbackName,
              ),
            ),
          );
        }
      }
    } finally {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }

    return '安装成功，共写入 $copiedCount 个文件至 Mods 目录！';
  }

  Future<void> _collectModRoots(Directory dir, List<Directory> out) async {
    final manifest = File(p.join(dir.path, 'manifest.json'));
    if (await manifest.exists()) {
      out.add(dir);
      return;
    }
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is Directory) {
        await _collectModRoots(entity, out);
      }
    }
  }

  Future<int> _copyDirRecursive(Directory src, Directory dst) async {
    if (!await dst.exists()) await dst.create(recursive: true);
    int count = 0;
    await for (final entity in src.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        count += await _copyDirRecursive(
          entity,
          Directory(p.join(dst.path, name)),
        );
      } else if (entity is File) {
        await entity.copy(p.join(dst.path, name));
        count++;
      }
    }
    return count;
  }

  /// Android SMAPI 手机版适配：调用系统分享/打开方式，将 `.zip` 交给 SMAPI Android Launcher 导入安装
  Future<void> shareZipToAndroidSmapi(String zipPath, String modName) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      throw Exception('压缩包不存在，请重新下载。');
    }
    await Share.shareXFiles(
      [XFile(zipPath, mimeType: 'application/zip')],
      subject: '安装星露谷 MOD：$modName',
      text: '请选择 SMAPI Launcher 导入此星露谷 MOD 压缩包',
    );
  }

  /// 自动检测 Windows 常见 Steam / GOG / Xbox 星露谷 Mods 目录
  Future<String?> detectWindowsModsDir() async {
    if (!Platform.isWindows) return null;
    const candidates = [
      r'C:\Program Files (x86)\Steam\steamapps\common\Stardew Valley\Mods',
      r'D:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
      r'E:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
      r'F:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
      r'G:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
      r'K:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
      r'C:\Program Files (x86)\GOG Galaxy\Games\Stardew Valley\Mods',
    ];
    for (final path in candidates) {
      if (await Directory(path).exists()) {
        return path;
      }
    }
    return null;
  }

  /// 返回 Android SMAPI 1.6 手机版默认 Mods 目录路径参考（注意大写 Mods）
  static const String androidSmapiDefaultModsPath =
      '/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods';
}
