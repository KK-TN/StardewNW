import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/mod_models.dart';
import 'app_log_service.dart';
import 'nexus_api_service.dart';
import 'settings_service.dart';

/// 账号数据同步服务（坚持零后端方案）
/// 1. 坚果云 / 通用 WebDAV 按账号独立文件双向智能合并同步（`StardewNW/account_<key>.json`）；
/// 2. 一键导出/导入 `.json` 账号备份包（收藏清单 + 浏览历史 + 下载记录清单）；
/// 3. N 网官方云端 Tracked Mods（关注收藏）拉取合并。
class AccountSyncService extends ChangeNotifier {
  AccountSyncService({
    required this.settingsService,
    required this.apiService,
  }) {
    // 使用独立直连 Dio 连接坚果云等国内 WebDAV，避免外网代理干扰或拖慢速度
    _davDio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 25),
        validateStatus: (code) => code != null && code < 500,
      ),
    );

    // 绑定自动防抖同步钩子
    settingsService.onAccountDataMutated = _scheduleAutoSync;
    settingsService.onAccountSwitched = _triggerImmediateAutoSyncIfEnabled;
  }

  final SettingsService settingsService;
  final NexusApiService apiService;
  late final Dio _davDio;

  Timer? _debounceTimer;
  bool _syncing = false;
  String? _lastError;

  bool get isSyncing => _syncing;
  String? get lastError => _lastError;

  void _scheduleAutoSync() {
    final cfg = settingsService.webDavConfig;
    if (!cfg.autoSync || !cfg.isConfigured) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 4), () {
      syncWithWebDav(silent: true);
    });
  }

  void _triggerImmediateAutoSyncIfEnabled() {
    final cfg = settingsService.webDavConfig;
    if (!cfg.autoSync || !cfg.isConfigured) return;
    _debounceTimer?.cancel();
    syncWithWebDav(silent: true);
  }

  /// 生成 WebDAV Basic Auth 请求头
  Map<String, String> _basicAuthHeaders(WebDavSyncConfig cfg) {
    final token = base64Encode(
      utf8.encode('${cfg.username.trim()}:${cfg.password.trim()}'),
    );
    return {
      'Authorization': 'Basic $token',
      'User-Agent': 'StardewNW/1.7.0',
    };
  }

  String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.endsWith('/') ? trimmed : '$trimmed/';
  }

  String _cleanRemoteDir(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    return cleaned.isEmpty ? 'StardewNW' : cleaned;
  }

  String _remoteDirUrl(WebDavSyncConfig cfg) {
    return '${_normalizeBaseUrl(cfg.serverUrl)}${_cleanRemoteDir(cfg.remoteDir)}/';
  }

  String _remoteAccountFileUrl(WebDavSyncConfig cfg, String accountKey) {
    return '${_remoteDirUrl(cfg)}account_$accountKey.json';
  }

  /// 测试 WebDAV 服务器连通性与账号密码，并自动创建同步子目录
  Future<String> testWebDavConnection(WebDavSyncConfig cfg) async {
    if (!cfg.isConfigured) {
      throw Exception('请先填写完整的 WebDAV 服务器地址、账号与应用密码。');
    }
    final baseUrl = _normalizeBaseUrl(cfg.serverUrl);
    final headers = {
      ..._basicAuthHeaders(cfg),
      'Depth': '0',
    };

    final resp = await _davDio.request<dynamic>(
      baseUrl,
      options: Options(method: 'PROPFIND', headers: headers),
    );
    final status = resp.statusCode ?? 0;
    if (status == 401 || status == 403) {
      throw Exception('账号或应用密码不正确（HTTP $status），请确认使用的是坚果云「应用专用密码」而非登录密码。');
    }
    if (status < 200 || status >= 400) {
      throw Exception('连接 WebDAV 失败（HTTP $status），请检查服务器地址是否正确。');
    }

    await _ensureRemoteDir(cfg);
    return '连接成功！已就绪同步目录：/${_cleanRemoteDir(cfg.remoteDir)}/';
  }

  Future<void> _ensureRemoteDir(WebDavSyncConfig cfg) async {
    final dirUrl = _remoteDirUrl(cfg);
    final resp = await _davDio.request<dynamic>(
      dirUrl,
      options: Options(
        method: 'MKCOL',
        headers: _basicAuthHeaders(cfg),
      ),
    );
    final code = resp.statusCode ?? 0;
    // 201 创建成功，405/301/200/204 表示目录已存在
    if (code == 401 || code == 403) {
      throw Exception('无权限创建同步目录（HTTP $code），请检查应用密码权限。');
    }
  }

  /// 执行当前账号的 WebDAV 智能双向合并同步：
  /// 1. 拉取云端当前账号快照（若首次同步为 404 则跳过拉取）；
  /// 2. 与本地智能合并取并集（不覆盖、不丢失任一端数据）；
  /// 3. 将合并后的完整最新快照写回云端。
  Future<AccountMergeStats> syncWithWebDav({bool silent = false}) async {
    if (_syncing) {
      return const AccountMergeStats(
        addedFavorites: 0,
        addedHistory: 0,
        addedDownloads: 0,
      );
    }
    final cfg = settingsService.webDavConfig;
    if (!cfg.isConfigured) {
      throw Exception('尚未配置 WebDAV 云同步信息。');
    }

    _syncing = true;
    _lastError = null;
    notifyListeners();

    try {
      await _ensureRemoteDir(cfg);
      final accountKey = settingsService.activeAccountKey;
      final fileUrl = _remoteAccountFileUrl(cfg, accountKey);
      final headers = _basicAuthHeaders(cfg);

      AccountMergeStats stats = const AccountMergeStats(
        addedFavorites: 0,
        addedHistory: 0,
        addedDownloads: 0,
      );

      // 1. 拉取云端该账号文件并合并到本地
      final getResp = await _davDio.get<String>(
        fileUrl,
        options: Options(
          headers: headers,
          responseType: ResponseType.plain,
        ),
      );
      final getCode = getResp.statusCode ?? 0;
      if (getCode == 401 || getCode == 403) {
        throw Exception('WebDAV 鉴权失败（HTTP $getCode），请核对账号与应用密码。');
      }
      if (getCode >= 200 && getCode < 300) {
        final raw = getResp.data;
        if (raw != null && raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            stats = await settingsService.mergeAccountSnapshot(
              decoded,
              notifySync: false,
            );
          }
        }
      }

      // 2. 将合并后的最新快照上传回云端
      final mergedPayload = const JsonEncoder.withIndent('  ')
          .convert(settingsService.exportAccountSnapshot());
      final putResp = await _davDio.put<dynamic>(
        fileUrl,
        data: mergedPayload,
        options: Options(
          headers: {
            ...headers,
            'Content-Type': 'application/json; charset=utf-8',
          },
        ),
      );
      final putCode = putResp.statusCode ?? 0;
      if (putCode < 200 || putCode >= 300) {
        throw Exception('上传账号数据到云端失败（HTTP $putCode）。');
      }

      await settingsService.updateWebDavConfig(
        cfg.copyWith(lastSyncedAt: DateTime.now()),
      );
      AppLogService.instance.info(
        'WebDAV',
        '账号 [$accountKey] 同步完成：新增收藏 ${stats.addedFavorites} / 历史 ${stats.addedHistory} / 下载 ${stats.addedDownloads}',
      );
      return stats;
    } catch (e) {
      _lastError = e.toString();
      AppLogService.instance.error('WebDAV', '云同步失败：$e');
      if (!silent) rethrow;
      return const AccountMergeStats(
        addedFavorites: 0,
        addedHistory: 0,
        addedDownloads: 0,
      );
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// 一键导出当前账号完整备份文件（.json）
  Future<String?> exportBackupToFile() async {
    final snapshot = settingsService.exportAccountSnapshot();
    final jsonText = const JsonEncoder.withIndent('  ').convert(snapshot);
    final safeAcct = settingsService.activeAccountKey;
    final dateTag = DateTime.now()
        .toIso8601String()
        .substring(0, 10)
        .replaceAll('-', '');
    final defaultName = 'StardewNW_${safeAcct}_$dateTag.json';

    if (Platform.isAndroid) {
      final dir = (await getExternalStorageDirectory()) ??
          await getApplicationDocumentsDirectory();
      final backupDir = Directory(p.join(dir.path, 'StardewNW_Backups'));
      if (!await backupDir.exists()) {
        await backupDir.create(recursive: true);
      }
      final file = File(p.join(backupDir.path, defaultName));
      await file.writeAsString(jsonText, flush: true);
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/json')],
        subject: '星露谷NW 账号数据备份',
        text: '星露谷NW 账号（${settingsService.userProfile.displayAccountLabel}）备份文件',
      );
      return file.path;
    }

    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出星露谷NW 账号备份文件',
      fileName: defaultName,
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (savePath == null || savePath.isEmpty) return null;
    final outPath = savePath.toLowerCase().endsWith('.json')
        ? savePath
        : '$savePath.json';
    await File(outPath).writeAsString(jsonText, flush: true);
    return outPath;
  }

  /// 从本地 .json 备份文件一键智能合并恢复到当前账号
  Future<AccountMergeStats?> importBackupFromFile() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择星露谷NW 账号备份文件 (.json)',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = picked?.files.single.path;
    if (path == null || path.isEmpty) return null;

    final raw = await File(path).readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> ||
        (decoded['favorites'] == null &&
            decoded['history'] == null &&
            decoded['downloads'] == null)) {
      throw Exception('该文件不是有效的星露谷NW 账号备份文件。');
    }
    return await settingsService.mergeAccountSnapshot(decoded);
  }

  /// 从 N 网官方拉取当前账号的「Tracked Mods（云端关注收藏）」合并进收藏清单（需已填 API Key）
  Future<int> syncNexusTrackedMods() async {
    final trackedIds = await apiService.fetchTrackedStardewModIds();
    if (trackedIds.isEmpty) return 0;

    final missingIds = trackedIds
        .where((id) => !settingsService.isFavorite(id))
        .take(40)
        .toList();
    if (missingIds.isEmpty) return 0;

    final fetched = <NexusMod>[];
    // 按 4 并发温和查询 MOD 详情，避免触发 N 网限流
    for (int i = 0; i < missingIds.length; i += 4) {
      final batch = missingIds.skip(i).take(4);
      final results = await Future.wait(
        batch.map((id) async {
          try {
            return await apiService.fetchModDetail(id);
          } catch (_) {
            return null;
          }
        }),
      );
      fetched.addAll(results.whereType<NexusMod>());
    }
    return await settingsService.upsertFavorites(fetched);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    super.dispose();
  }
}
