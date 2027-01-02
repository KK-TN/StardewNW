import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/mod_models.dart';
import 'android_storage_service.dart';
import 'local_mod_catalog_service.dart';

/// 分享清单导出格式
enum ModShareFormat {
  communityText('社区发帖纯文本 (.txt)', '.txt'),
  markdown('Markdown 完整清单 (.md)', '.md');

  const ModShareFormat(this.label, this.extension);
  final String label;
  final String extension;
}

/// 供生成分享清单使用的单条模组信息
class ShareModItem {
  const ShareModItem({
    required this.rawName,
    required this.zhName,
    required this.version,
    required this.author,
    required this.categoryGroupId,
    required this.nexusId,
    required this.enabled,
  });

  final String rawName;
  final String zhName;
  final String version;
  final String author;
  final String categoryGroupId;
  final int nexusId;
  final bool enabled;
}

/// 一键导出 MOD 分享清单服务（按大厅分类自动整理，支持直接复制发帖与导出 .txt / .md 文件）
class ModShareListService {
  /// 生成精美的 MOD 分享清单文本（支持小黑盒/小红书/抖音/贴吧纯文本与 Markdown 两种格式）
  static String generateShareText({
    required List<ShareModItem> items,
    required ModShareFormat format,
    bool enabledOnly = true,
    String title = '我的星露谷物语 MOD 分享清单',
    DateTime? generatedAt,
  }) {
    final filtered = enabledOnly
        ? items.where((m) => m.enabled).toList()
        : items.toList();
    final now = generatedAt ?? DateTime.now();
    final dateStr = DateFormat('yyyy-MM-dd').format(now);

    // 按 MOD 广场 7 大类顺序分组
    final groupsOrder = ModCategoryGroup.allGroups
        .where((g) => g.id != 'all')
        .toList();
    final byGroup = <String, List<ShareModItem>>{};
    for (final item in filtered) {
      final gid = groupsOrder.any((g) => g.id == item.categoryGroupId)
          ? item.categoryGroupId
          : 'misc';
      byGroup.putIfAbsent(gid, () => []).add(item);
    }

    for (final list in byGroup.values) {
      list.sort((a, b) {
        final da = _displayPrimaryName(a).toLowerCase();
        final db = _displayPrimaryName(b).toLowerCase();
        return da.compareTo(db);
      });
    }

    final buf = StringBuffer();
    if (format == ModShareFormat.markdown) {
      buf
        ..writeln('# $title')
        ..writeln()
        ..writeln(
          '> 共收录 **${filtered.length}** 个${enabledOnly ? "已启用" : "本地"} MOD · 整理于 $dateStr · 由 **星露谷NW** 一键生成',
        )
        ..writeln();

      if (filtered.isEmpty) {
        buf.writeln('_当前暂无可导出的模组。_');
        return buf.toString().trim();
      }

      for (final g in groupsOrder) {
        final list = byGroup[g.id];
        if (list == null || list.isEmpty) continue;
        buf
          ..writeln('## ${g.label}（${list.length}）')
          ..writeln();
        for (int i = 0; i < list.length; i++) {
          final m = list[i];
          final titleLine = _formatItemTitle(m);
          final ver = _formatVersion(m.version);
          final linkPart = m.nexusId > 0
              ? ' · [Nexus #${m.nexusId}](https://www.nexusmods.com/stardewvalley/mods/${m.nexusId})'
              : '';
          final stateTag = !enabledOnly && !m.enabled ? ' `已禁用`' : '';
          buf.writeln('${i + 1}. **$titleLine**$ver$stateTag$linkPart');
        }
        buf.writeln();
      }
      return buf.toString().trim();
    }

    // 社区发帖纯文本版（小黑盒 / 小红书 / 抖音 / 贴吧可直接粘贴）
    buf
      ..writeln('🌾 $title（共 ${filtered.length} 个${enabledOnly ? "已启用" : "本地"}）')
      ..writeln('整理日期：$dateStr | 工具：星露谷NW')
      ..writeln('');

    if (filtered.isEmpty) {
      buf.writeln('当前暂无可导出的模组。');
      return buf.toString().trim();
    }

    for (final g in groupsOrder) {
      final list = byGroup[g.id];
      if (list == null || list.isEmpty) continue;
      buf.writeln('【${g.label} · ${list.length}】');
      for (int i = 0; i < list.length; i++) {
        final m = list[i];
        final titleLine = _formatItemTitle(m);
        final ver = _formatVersion(m.version);
        final idPart = m.nexusId > 0 ? ' [N网#${m.nexusId}]' : '';
        final stateTag = !enabledOnly && !m.enabled ? '（已禁用）' : '';
        buf.writeln('${i + 1}. $titleLine$ver$stateTag$idPart');
      }
      buf.writeln('');
    }
    buf.writeln('—— 提示：在「星露谷NW」搜索框直接输入 N网编号（如 3753）即可直达对应 MOD ——');
    return buf.toString().trim();
  }

  static String _displayPrimaryName(ShareModItem m) {
    final zh = m.zhName.trim();
    if (zh.isNotEmpty) return zh;
    return m.rawName.trim();
  }

  static String _formatItemTitle(ShareModItem m) {
    final eng = LocalModCatalogService.extractOriginalEnglishName(m.rawName);
    final zh = m.zhName.trim();
    if (zh.isNotEmpty &&
        eng.isNotEmpty &&
        zh.toLowerCase() != eng.toLowerCase() &&
        !zh.contains(eng)) {
      return '$zh ($eng)';
    }
    return zh.isNotEmpty ? zh : m.rawName.trim();
  }

  static String _formatVersion(String raw) {
    final v = raw.trim();
    if (v.isEmpty || v == '-') return '';
    return v.toLowerCase().startsWith('v') ? ' $v' : ' v$v';
  }

  /// 将生成的分享清单保存为本地 `.txt` / `.md` 文件（Android 存入 Download/StardewNW，Windows 弹出另存为窗口）
  static Future<({bool saved, bool cancelled, String location, String targetDir})>
      exportShareListToFile({
    required String content,
    required ModShareFormat format,
  }) async {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final fileName = '星露谷NW_MOD分享清单_$stamp${format.extension}';

    if (Platform.isAndroid) {
      final tmpDir = await getTemporaryDirectory();
      final tmpFile = File(p.join(tmpDir.path, fileName));
      await tmpFile.writeAsString(content);
      try {
        final savedLoc = await AndroidStorageService.exportFileToDownloads(
          sourcePath: tmpFile.path,
          displayName: fileName,
        );
        return (saved: true, cancelled: false, location: savedLoc, targetDir: '');
      } finally {
        try {
          if (await tmpFile.exists()) await tmpFile.delete();
        } catch (_) {}
      }
    }

    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出星露谷 MOD 分享清单',
      fileName: fileName,
    );
    if (savePath == null || savePath.trim().isEmpty) {
      return (saved: false, cancelled: true, location: '', targetDir: '');
    }
    var finalPath = savePath.trim();
    if (p.extension(finalPath).isEmpty) {
      finalPath = '$finalPath${format.extension}';
    }
    final outFile = File(finalPath);
    await outFile.parent.create(recursive: true);
    await outFile.writeAsString(content);
    return (
      saved: true,
      cancelled: false,
      location: finalPath,
      targetDir: p.dirname(finalPath),
    );
  }
}
