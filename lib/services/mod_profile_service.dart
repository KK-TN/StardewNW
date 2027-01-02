import 'dart:io';
import 'package:path/path.dart' as p;
import 'android_storage_service.dart';
import 'local_mod_health_service.dart';

/// 单个本地模组方案（Profile 预设，如「单人重度美化」「好友联机轻量档」）
class ModProfilePreset {
  const ModProfilePreset({
    required this.id,
    required this.name,
    required this.enabledUniqueIds,
    required this.enabledFolderRoots,
    required this.createdAt,
    required this.updatedAt,
    this.note = '',
  });

  final String id;
  final String name;
  final String note;

  /// 该方案下应处于「启用」状态的模组 UniqueID 集合（小写去重）
  final List<String> enabledUniqueIds;

  /// 该方案下应处于「启用」状态的纯净文件夹名集合（去除前导禁用点号 `.`，小写去重，兜底无 UniqueID 模组）
  final List<String> enabledFolderRoots;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 记录的启用模组总数（取两个集合中的主锚点数量）
  int get savedEnabledCount =>
      enabledFolderRoots.isNotEmpty ? enabledFolderRoots.length : enabledUniqueIds.length;

  ModProfilePreset copyWith({
    String? name,
    String? note,
    List<String>? enabledUniqueIds,
    List<String>? enabledFolderRoots,
    DateTime? updatedAt,
  }) {
    return ModProfilePreset(
      id: id,
      name: name ?? this.name,
      note: note ?? this.note,
      enabledUniqueIds: enabledUniqueIds ?? this.enabledUniqueIds,
      enabledFolderRoots: enabledFolderRoots ?? this.enabledFolderRoots,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'note': note,
        'enabledUniqueIds': enabledUniqueIds,
        'enabledFolderRoots': enabledFolderRoots,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory ModProfilePreset.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final uidsRaw = json['enabledUniqueIds'] as List<dynamic>? ?? const [];
    final foldersRaw = json['enabledFolderRoots'] as List<dynamic>? ?? const [];
    return ModProfilePreset(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '未命名方案').toString(),
      note: (json['note'] ?? '').toString(),
      enabledUniqueIds: uidsRaw.map((e) => e.toString().toLowerCase()).toList(),
      enabledFolderRoots:
          foldersRaw.map((e) => e.toString().toLowerCase()).toList(),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ?? now,
    );
  }
}

/// 将本机模组切换到某个方案前计算出的精确变更差异
class ModProfileDiff {
  const ModProfileDiff({
    required this.toEnableFolders,
    required this.toDisableFolders,
    required this.matchedEnabledCount,
    required this.missingInDiskCount,
  });

  /// 当前已禁用但方案要求启用的文件夹名列表（含前导 `.`）
  final List<String> toEnableFolders;

  /// 当前已启用但方案要求禁用的文件夹名列表
  final List<String> toDisableFolders;

  /// 本机存在且符合方案启用要求的模组数
  final int matchedEnabledCount;

  /// 方案曾保存但目前已从硬盘卸载的模组估算数
  final int missingInDiskCount;

  bool get isAlreadyMatching =>
      toEnableFolders.isEmpty && toDisableFolders.isEmpty;

  int get totalChanges => toEnableFolders.length + toDisableFolders.length;
}

/// 本地模组方案（Profiles）快照生成、差异计算与双端批量切换服务
class ModProfileService {
  static String normalizeFolderRoot(String folderName) =>
      folderName.trim().replaceFirst(RegExp(r'^\.+'), '').toLowerCase();

  /// 从当前本机已启用的本地模组创建一个新方案快照
  static ModProfilePreset createFromCurrentMods({
    required String id,
    required String name,
    String note = '',
    required List<LocalModHealthInput> mods,
  }) {
    final now = DateTime.now();
    final enabledUids = <String>{};
    final enabledRoots = <String>{};
    for (final m in mods) {
      if (!m.enabled) continue;
      final root = normalizeFolderRoot(m.folderName);
      if (root.isNotEmpty) enabledRoots.add(root);
      if (m.uniqueId.trim().isNotEmpty) {
        enabledUids.add(m.uniqueId.trim().toLowerCase());
      }
    }
    return ModProfilePreset(
      id: id,
      name: name.trim(),
      note: note.trim(),
      enabledUniqueIds: enabledUids.toList()..sort(),
      enabledFolderRoots: enabledRoots.toList()..sort(),
      createdAt: now,
      updatedAt: now,
    );
  }

  /// 计算切换到指定方案需要启用 / 禁用的精确模组列表
  static ModProfileDiff computeSwitchDiff({
    required ModProfilePreset profile,
    required List<LocalModHealthInput> currentMods,
  }) {
    final targetUids = profile.enabledUniqueIds
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final targetRoots = profile.enabledFolderRoots
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();

    final toEnable = <String>[];
    final toDisable = <String>[];
    int matchedEnabled = 0;

    for (final mod in currentMods) {
      final root = normalizeFolderRoot(mod.folderName);
      final uid = mod.uniqueId.trim().toLowerCase();
      final shouldEnable = (uid.isNotEmpty && targetUids.contains(uid)) ||
          (root.isNotEmpty && targetRoots.contains(root));
      if (shouldEnable) {
        matchedEnabled++;
        if (!mod.enabled) {
          toEnable.add(mod.folderName);
        }
      } else {
        if (mod.enabled) {
          toDisable.add(mod.folderName);
        }
      }
    }

    final expectedCount = profile.savedEnabledCount;
    final missingCount =
        expectedCount > matchedEnabled ? expectedCount - matchedEnabled : 0;

    return ModProfileDiff(
      toEnableFolders: toEnable,
      toDisableFolders: toDisable,
      matchedEnabledCount: matchedEnabled,
      missingInDiskCount: missingCount,
    );
  }

  /// 双端批量执行方案切换（Android 走 Shizuku，Windows 走本地目录重命名）
  static Future<({int succeeded, int failed})> applyProfileSwitch({
    required ModProfileDiff diff,
    required String modsDir,
    required bool useAndroidShizuku,
    void Function(int done, int total)? onProgress,
  }) async {
    final allFolders = [...diff.toEnableFolders, ...diff.toDisableFolders];
    int succeeded = 0;
    int failed = 0;

    for (int i = 0; i < allFolders.length; i++) {
      final folder = allFolders[i];
      onProgress?.call(i, allFolders.length);
      try {
        if (useAndroidShizuku) {
          final ok = await AndroidStorageService.shizukuToggleMod(
            modsDir,
            folder,
          );
          if (ok) {
            succeeded++;
          } else {
            failed++;
          }
        } else {
          final srcDir = Directory(p.join(modsDir, folder));
          final newName = folder.startsWith('.')
              ? folder.replaceFirst(RegExp(r'^\.+'), '')
              : '.$folder';
          await srcDir.rename(p.join(modsDir, newName));
          succeeded++;
        }
      } catch (_) {
        failed++;
      }
    }
    onProgress?.call(allFolders.length, allFolders.length);
    return (succeeded: succeeded, failed: failed);
  }
}
