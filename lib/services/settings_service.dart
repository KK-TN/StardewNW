import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/mod_models.dart';
import 'mod_profile_service.dart';

/// 账号快照合并结果统计
class AccountMergeStats {
  const AccountMergeStats({
    required this.addedFavorites,
    required this.addedHistory,
    required this.addedDownloads,
  });

  final int addedFavorites;
  final int addedHistory;
  final int addedDownloads;

  int get totalAdded => addedFavorites + addedHistory + addedDownloads;
}

/// 本地配置、N 网账号信息、按账号独立分仓的收藏清单/浏览历史/下载记录与 WebDAV 配置管理服务
class SettingsService extends ChangeNotifier {
  static const _kIsPremium = 'is_premium_account';
  static const _kApiKey = 'nexus_api_key';
  static const _kAutoTranslate = 'auto_translate';
  static const _kUseProxy = 'use_custom_proxy';
  static const _kProxyHost = 'proxy_host';
  static const _kProxyPort = 'proxy_port';
  static const _kModsDir = 'game_mods_dir';
  static const _kDarkMode = 'dark_mode';
  static const _kOnlyCompat16 = 'only_compat_16';
  static const _kShowAdult = 'show_adult_content';
  static const _kFollowSystemFont = 'follow_system_font_v1';
  static const _kFontScale = 'custom_font_scale_v1';
  static const _kUserProfile = 'nexus_user_profile_v1';
  static const _kWebDavConfig = 'webdav_sync_config_v1';
  static const _kModCategoryCache = 'local_mod_category_cache_v1';
  static const _kModProfiles = 'local_mod_profiles_v1';

  // 旧版全局键（升级 v1.7.0 时自动迁移到当前账号分仓，绝不丢失已有数据）
  static const _kLegacyFavorites = 'favorite_mods_v1';
  static const _kLegacyDownloads = 'downloaded_mods_v1';
  static const _kLegacyHistory = 'browsing_history_v1';
  static const _kLegacyMigrated = 'account_bucket_migrated_v1';

  SharedPreferences? _prefs;
  AppSettings _settings = const AppSettings();
  NexusUserProfile _userProfile = const NexusUserProfile();
  WebDavSyncConfig _webDavConfig = const WebDavSyncConfig();

  // 当前激活账号分仓内存态
  String _activeBucketKey = 'guest';
  final Map<int, Map<String, dynamic>> _favorites = {};
  final List<DownloadedModRecord> _downloads = [];
  final List<Map<String, dynamic>> _history = [];
  final Set<int> _endorsedModIds = {};
  final Map<int, String> _modCategoryCache = {};
  final List<ModProfilePreset> _modProfiles = [];

  /// 外部监听回调：账号数据变更时通知自动云同步服务（带防抖）
  VoidCallback? onAccountDataMutated;

  /// 外部监听回调：登录或切换账号后触发自动从云端拉取合并
  VoidCallback? onAccountSwitched;

  AppSettings get settings => _settings;
  NexusUserProfile get userProfile => _userProfile;
  WebDavSyncConfig get webDavConfig => _webDavConfig;
  String get activeAccountKey => _activeBucketKey;
  List<DownloadedModRecord> get downloads => List.unmodifiable(_downloads);
  List<Map<String, dynamic>> get browsingHistory => List.unmodifiable(_history);
  List<ModProfilePreset> get modProfiles => List.unmodifiable(_modProfiles);

  /// 所有已收藏 MOD 的基本信息列表（按最近收藏倒序）
  List<Map<String, dynamic>> get favoriteItems =>
      _favorites.values.toList().reversed.toList();

  String _favKey(String bucket) => 'acct_${bucket}_favorites_v1';
  String _histKey(String bucket) => 'acct_${bucket}_history_v1';
  String _dlKey(String bucket) => 'acct_${bucket}_downloads_v1';
  String _endorseKey(String bucket) => 'acct_${bucket}_endorsed_v1';

  /// 检查当前登录账号是否已点赞指定 MOD
  bool isEndorsed(int modId) => _endorsedModIds.contains(modId);

  /// 记录并持久化当前账号对某 MOD 的点赞状态（按账号独立分仓）
  Future<void> setEndorsed(int modId, bool endorsed) async {
    if (modId <= 0) return;
    if (endorsed) {
      _endorsedModIds.add(modId);
    } else {
      _endorsedModIds.remove(modId);
    }
    await _prefs?.setString(
      _endorseKey(_activeBucketKey),
      jsonEncode(_endorsedModIds.toList()),
    );
    notifyListeners();
  }

  /// 获取指定 Nexus Mod ID 已缓存的官方原始分类名（优先持久化缓存，其次浏览历史/收藏清单）
  String? getCachedModCategory(int modId) {
    if (modId <= 0) return null;
    final direct = _modCategoryCache[modId];
    if (direct != null && direct.isNotEmpty) return direct;
    final favCat = _favorites[modId]?['categoryName']?.toString().trim() ?? '';
    if (favCat.isNotEmpty) {
      _modCategoryCache[modId] = favCat;
      return favCat;
    }
    for (final h in _history) {
      final id = int.tryParse(h['modId']?.toString() ?? '') ?? 0;
      if (id == modId) {
        final cat = h['categoryName']?.toString().trim() ?? '';
        if (cat.isNotEmpty) {
          _modCategoryCache[modId] = cat;
          return cat;
        }
      }
    }
    return null;
  }

  /// 批量写入并持久化 N 网官方原始分类缓存（用于本地模组页与 MOD 广场分类 100% 同步）
  Future<void> cacheModCategories(Map<int, String> entries) async {
    bool changed = false;
    entries.forEach((id, cat) {
      final clean = cat.trim();
      if (id > 0 && clean.isNotEmpty && _modCategoryCache[id] != clean) {
        _modCategoryCache[id] = clean;
        changed = true;
      }
    });
    if (!changed) return;
    if (_modCategoryCache.length > 2000) {
      final keysToRemove =
          _modCategoryCache.keys.take(_modCategoryCache.length - 1800).toList();
      for (final k in keysToRemove) {
        _modCategoryCache.remove(k);
      }
    }
    final serialized = _modCategoryCache.map((k, v) => MapEntry(k.toString(), v));
    await _prefs?.setString(_kModCategoryCache, jsonEncode(serialized));
  }

  /// 保存或更新一个本地模组预设方案（按 ID 去重置顶并持久化）
  Future<void> saveModProfile(ModProfilePreset profile) async {
    final idx = _modProfiles.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      _modProfiles[idx] = profile;
    } else {
      _modProfiles.insert(0, profile);
    }
    await _prefs?.setString(
      _kModProfiles,
      jsonEncode(_modProfiles.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
  }

  /// 删除指定 ID 的本地模组预设方案
  Future<void> deleteModProfile(String id) async {
    _modProfiles.removeWhere((p) => p.id == id);
    await _prefs?.setString(
      _kModProfiles,
      jsonEncode(_modProfiles.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
  }

  /// 初始化并从本地磁盘加载全局设置与当前账号独立分仓数据
  Future<void> init({SharedPreferences? prefsOverride}) async {
    _prefs = prefsOverride ?? await SharedPreferences.getInstance();
    _settings = AppSettings(
      isPremiumAccount: _prefs?.getBool(_kIsPremium) ?? false,
      nexusApiKey: _prefs?.getString(_kApiKey) ?? '',
      autoTranslate: _prefs?.getBool(_kAutoTranslate) ?? true,
      useCustomProxy: _prefs?.getBool(_kUseProxy) ?? false,
      proxyHost: _prefs?.getString(_kProxyHost) ?? '127.0.0.1',
      proxyPort: _prefs?.getString(_kProxyPort) ?? '7890',
      gameModsDir: _prefs?.getString(_kModsDir) ?? '',
      darkMode: _prefs?.getBool(_kDarkMode) ?? false,
      onlyCompatible16: _prefs?.getBool(_kOnlyCompat16) ?? false,
      showAdultContent: _prefs?.getBool(_kShowAdult) ?? false,
      followSystemFont: _prefs?.getBool(_kFollowSystemFont) ?? true,
      fontScale: (_prefs?.getDouble(_kFontScale) ?? 1.0).clamp(0.80, 1.30).toDouble(),
    );

    final userRaw = _prefs?.getString(_kUserProfile);
    if (userRaw != null && userRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(userRaw);
        if (decoded is Map<String, dynamic>) {
          _userProfile = NexusUserProfile.fromJson(decoded);
        }
      } catch (_) {}
    }

    final webDavRaw = _prefs?.getString(_kWebDavConfig);
    if (webDavRaw != null && webDavRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(webDavRaw);
        if (decoded is Map<String, dynamic>) {
          _webDavConfig = WebDavSyncConfig.fromJson(decoded);
        }
      } catch (_) {}
    }

    final catCacheRaw = _prefs?.getString(_kModCategoryCache);
    if (catCacheRaw != null && catCacheRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(catCacheRaw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final id = int.tryParse(k.toString()) ?? 0;
            final cat = v?.toString().trim() ?? '';
            if (id > 0 && cat.isNotEmpty) {
              _modCategoryCache[id] = cat;
            }
          });
        }
      } catch (_) {}
    }

    final profilesRaw = _prefs?.getString(_kModProfiles);
    if (profilesRaw != null && profilesRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(profilesRaw);
        if (decoded is List) {
          _modProfiles
            ..clear()
            ..addAll(
              decoded
                  .whereType<Map<String, dynamic>>()
                  .map(ModProfilePreset.fromJson),
            );
        }
      } catch (_) {}
    }

    _activeBucketKey = _userProfile.accountStorageKey;
    await _migrateLegacyGlobalDataIfNeeded(_activeBucketKey);
    _loadBucketIntoMemory(_activeBucketKey);

    notifyListeners();
  }

  /// 平滑迁移旧版全局收藏/历史/下载记录到当前账号分仓，升级零丢失
  Future<void> _migrateLegacyGlobalDataIfNeeded(String targetBucket) async {
    if (_prefs?.getBool(_kLegacyMigrated) == true) return;

    final legacyFav = _prefs?.getString(_kLegacyFavorites);
    final legacyHist = _prefs?.getString(_kLegacyHistory);
    final legacyDl = _prefs?.getString(_kLegacyDownloads);

    if (legacyFav != null &&
        legacyFav.isNotEmpty &&
        (_prefs?.getString(_favKey(targetBucket))?.isEmpty ?? true)) {
      await _prefs?.setString(_favKey(targetBucket), legacyFav);
    }
    if (legacyHist != null &&
        legacyHist.isNotEmpty &&
        (_prefs?.getString(_histKey(targetBucket))?.isEmpty ?? true)) {
      await _prefs?.setString(_histKey(targetBucket), legacyHist);
    }
    if (legacyDl != null &&
        legacyDl.isNotEmpty &&
        (_prefs?.getString(_dlKey(targetBucket))?.isEmpty ?? true)) {
      await _prefs?.setString(_dlKey(targetBucket), legacyDl);
    }
    await _prefs?.setBool(_kLegacyMigrated, true);
  }

  /// 检查某个账号分仓是否存在任何已保存记录
  bool _bucketHasAnyData(String bucket) {
    final f = _prefs?.getString(_favKey(bucket)) ?? '';
    final h = _prefs?.getString(_histKey(bucket)) ?? '';
    final d = _prefs?.getString(_dlKey(bucket)) ?? '';
    return (f.length > 2) || (h.length > 2) || (d.length > 2);
  }

  /// 从磁盘将指定账号分仓载入内存
  void _loadBucketIntoMemory(String bucket) {
    _activeBucketKey = bucket;
    _favorites.clear();
    _history.clear();
    _downloads.clear();
    _endorsedModIds.clear();

    final endorseRaw = _prefs?.getString(_endorseKey(bucket));
    if (endorseRaw != null && endorseRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(endorseRaw);
        if (decoded is List) {
          for (final item in decoded) {
            final id = int.tryParse(item.toString());
            if (id != null && id > 0) _endorsedModIds.add(id);
          }
        }
      } catch (_) {}
    }

    final favRaw = _prefs?.getString(_favKey(bucket));
    if (favRaw != null && favRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(favRaw) as List<dynamic>;
        for (final item in decoded) {
          if (item is Map<String, dynamic> && item['modId'] != null) {
            final id = int.tryParse(item['modId'].toString());
            if (id != null) {
              _favorites[id] = Map<String, dynamic>.from(item);
            }
          }
        }
      } catch (_) {}
    }

    final histRaw = _prefs?.getString(_histKey(bucket));
    if (histRaw != null && histRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(histRaw) as List<dynamic>;
        _history.addAll(
          decoded
              .whereType<Map<String, dynamic>>()
              .map((e) => Map<String, dynamic>.from(e)),
        );
      } catch (_) {}
    }

    final dlRaw = _prefs?.getString(_dlKey(bucket));
    if (dlRaw != null && dlRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(dlRaw) as List<dynamic>;
        _downloads.addAll(
          decoded
              .whereType<Map<String, dynamic>>()
              .map(DownloadedModRecord.fromJson),
        );
      } catch (_) {}
    }
  }

  Future<void> _persistActiveBucket() async {
    await _prefs?.setString(
      _favKey(_activeBucketKey),
      jsonEncode(_favorites.values.toList()),
    );
    await _prefs?.setString(
      _histKey(_activeBucketKey),
      jsonEncode(_history),
    );
    await _prefs?.setString(
      _dlKey(_activeBucketKey),
      jsonEncode(_downloads.map((e) => e.toJson()).toList()),
    );
  }

  /// 更新 WebDAV 云同步配置
  Future<void> updateWebDavConfig(WebDavSyncConfig next) async {
    _webDavConfig = next;
    await _prefs?.setString(_kWebDavConfig, jsonEncode(next.toJson()));
    notifyListeners();
  }

  /// 记录一次 MOD 浏览历史（按当前账号分仓保存，自动去重置顶，最多保留 100 条）
  Future<void> recordModVisit(NexusMod mod, {String? zhTitle}) async {
    _history.removeWhere((item) => item['modId'] == mod.modId);
    _history.insert(0, {
      'modId': mod.modId,
      'name': zhTitle != null && zhTitle.isNotEmpty ? zhTitle : mod.name,
      'rawName': mod.name,
      'summary': mod.summary,
      'author': mod.author,
      'pictureUrl': mod.pictureUrl,
      'categoryName': mod.categoryName,
      'visitedAt': DateTime.now().toIso8601String(),
    });
    if (_history.length > 100) {
      _history.removeRange(100, _history.length);
    }
    if (mod.modId > 0 && mod.categoryName.trim().isNotEmpty) {
      _modCategoryCache[mod.modId] = mod.categoryName.trim();
    }
    await _prefs?.setString(_histKey(_activeBucketKey), jsonEncode(_history));
    notifyListeners();
    onAccountDataMutated?.call();
  }

  /// 清空当前账号的浏览历史
  Future<void> clearBrowsingHistory() async {
    _history.clear();
    await _prefs?.remove(_histKey(_activeBucketKey));
    notifyListeners();
    onAccountDataMutated?.call();
  }

  /// 更新全局设置并写入本地
  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    await _prefs?.setBool(_kIsPremium, next.isPremiumAccount);
    await _prefs?.setString(_kApiKey, next.nexusApiKey.trim());
    await _prefs?.setBool(_kAutoTranslate, next.autoTranslate);
    await _prefs?.setBool(_kUseProxy, next.useCustomProxy);
    await _prefs?.setString(_kProxyHost, next.proxyHost.trim());
    await _prefs?.setString(_kProxyPort, next.proxyPort.trim());
    await _prefs?.setString(_kModsDir, next.gameModsDir.trim());
    await _prefs?.setBool(_kDarkMode, next.darkMode);
    await _prefs?.setBool(_kOnlyCompat16, next.onlyCompatible16);
    await _prefs?.setBool(_kShowAdult, next.showAdultContent);
    await _prefs?.setBool(_kFollowSystemFont, next.followSystemFont);
    await _prefs?.setDouble(
      _kFontScale,
      next.fontScale.clamp(0.80, 1.30).toDouble(),
    );
    notifyListeners();
  }

  /// 通知本地模组页强制重新扫描磁盘（用于覆盖汉化、重复装入等文件变更场景）
  void notifyLocalModsMutated() {
    notifyListeners();
  }

  /// 保存已登录的 Nexus Mods 账号信息，并自动切换到该账号专属的数据分仓
  Future<void> updateUserProfile(
    NexusUserProfile profile, {
    String? apiKey,
  }) async {
    final prevBucket = _activeBucketKey;
    final prevSnapshot = exportAccountSnapshot();

    // 先落盘保护旧分仓数据
    await _persistActiveBucket();

    _userProfile = profile;
    await _prefs?.setString(_kUserProfile, jsonEncode(profile.toJson()));

    final nextBucket = profile.accountStorageKey;
    if (nextBucket != prevBucket) {
      final targetWasEmpty = !_bucketHasAnyData(nextBucket);
      _loadBucketIntoMemory(nextBucket);

      // 若是从游客态首次登录到一个全新的账号分仓，贴心把游客期间的收藏/历史/下载一并继承过来
      if (prevBucket == 'guest' && targetWasEmpty) {
        await mergeAccountSnapshot(prevSnapshot, notifySync: false);
      }
    }

    final nextSettings = _settings.copyWith(
      isPremiumAccount: profile.isPremium,
      nexusApiKey: apiKey ?? _settings.nexusApiKey,
    );
    await updateSettings(nextSettings);

    if (profile.isSignedIn) {
      onAccountSwitched?.call();
    }
  }

  /// 退出 Nexus Mods 账号登录：自动封存当前账号的收藏/历史/下载数据（绝不删除），切回游客视图
  Future<void> logoutUser() async {
    await _persistActiveBucket();
    _userProfile = const NexusUserProfile();
    await _prefs?.remove(_kUserProfile);
    _loadBucketIntoMemory('guest');
    await updateSettings(
      _settings.copyWith(isPremiumAccount: false, nexusApiKey: ''),
    );
  }

  /// 检查指定 MOD 在当前账号下是否已收藏
  bool isFavorite(int modId) => _favorites.containsKey(modId);

  /// 切换当前账号下的收藏状态
  Future<void> toggleFavorite(NexusMod mod) async {
    if (_favorites.containsKey(mod.modId)) {
      _favorites.remove(mod.modId);
    } else {
      _favorites[mod.modId] = {
        'modId': mod.modId,
        'name': mod.name,
        'summary': mod.summary,
        'author': mod.author,
        'pictureUrl': mod.pictureUrl,
        'categoryName': mod.categoryName,
        'savedAt': DateTime.now().toIso8601String(),
      };
    }
    await _prefs?.setString(
      _favKey(_activeBucketKey),
      jsonEncode(_favorites.values.toList()),
    );
    notifyListeners();
    onAccountDataMutated?.call();
  }

  /// 批量写入收藏项（供 N 网官方 Tracked Mods 同步使用）
  Future<int> upsertFavorites(List<NexusMod> mods) async {
    int added = 0;
    for (final mod in mods) {
      if (!_favorites.containsKey(mod.modId)) {
        _favorites[mod.modId] = {
          'modId': mod.modId,
          'name': mod.name,
          'summary': mod.summary,
          'author': mod.author,
          'pictureUrl': mod.pictureUrl,
          'categoryName': mod.categoryName,
          'savedAt': DateTime.now().toIso8601String(),
        };
        added++;
      }
    }
    if (added > 0) {
      await _prefs?.setString(
        _favKey(_activeBucketKey),
        jsonEncode(_favorites.values.toList()),
      );
      notifyListeners();
      onAccountDataMutated?.call();
    }
    return added;
  }

  /// 添加或更新当前账号的下载记录
  Future<void> addDownloadRecord(DownloadedModRecord record) async {
    _downloads.removeWhere(
      (r) =>
          (record.localPath.isNotEmpty && r.localPath == record.localPath) ||
          r.syncRecordKey == record.syncRecordKey,
    );
    _downloads.insert(0, record);
    await _prefs?.setString(
      _dlKey(_activeBucketKey),
      jsonEncode(_downloads.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
    onAccountDataMutated?.call();
  }

  /// 删除单条已完成的下载记录（兼容本地文件与跨设备云端记录）
  Future<void> removeDownloadRecord(
    String localPath, {
    String? syncRecordKey,
  }) async {
    _downloads.removeWhere(
      (r) =>
          (localPath.isNotEmpty && r.localPath == localPath) ||
          (syncRecordKey != null && r.syncRecordKey == syncRecordKey),
    );
    await _prefs?.setString(
      _dlKey(_activeBucketKey),
      jsonEncode(_downloads.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
    onAccountDataMutated?.call();
  }

  /// 标记指定下载记录为已安装
  Future<void> markInstalled(String localPath) async {
    final idx = _downloads.indexWhere((r) => r.localPath == localPath);
    if (idx != -1) {
      final old = _downloads[idx];
      _downloads[idx] = DownloadedModRecord(
        modId: old.modId,
        fileId: old.fileId,
        modName: old.modName,
        fileName: old.fileName,
        localPath: old.localPath,
        downloadedAt: old.downloadedAt,
        installed: true,
      );
      await _prefs?.setString(
        _dlKey(_activeBucketKey),
        jsonEncode(_downloads.map((e) => e.toJson()).toList()),
      );
      notifyListeners();
      onAccountDataMutated?.call();
    }
  }

  /// 卸载指定本地模组后，同步复位下载管理中对应记录的「已安装」标记，避免下载管理与 MOD 详情页残留「已安装」
  Future<void> markUninstalledForMod({
    int nexusId = 0,
    String modName = '',
    String folderName = '',
  }) async {
    String norm(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5]'), '');

    final nameKey = norm(modName);
    final folderKey = norm(folderName.replaceFirst(RegExp(r'^\.+'), ''));
    bool changed = false;

    for (int i = 0; i < _downloads.length; i++) {
      final old = _downloads[i];
      if (!old.installed) continue;
      bool matched = nexusId > 0 && old.modId == nexusId;
      if (!matched) {
        final recName = norm(old.modName);
        final recFile = norm(old.fileName);
        if (nameKey.length >= 4 &&
            (recName == nameKey ||
                recFile == nameKey ||
                recFile.contains(nameKey) ||
                nameKey.contains(recName) && recName.length >= 5)) {
          matched = true;
        } else if (folderKey.length >= 4 &&
            (recName == folderKey ||
                recFile == folderKey ||
                recFile.contains(folderKey))) {
          matched = true;
        }
      }
      if (matched) {
        _downloads[i] = DownloadedModRecord(
          modId: old.modId,
          fileId: old.fileId,
          modName: old.modName,
          fileName: old.fileName,
          localPath: old.localPath,
          downloadedAt: old.downloadedAt,
          installed: false,
        );
        changed = true;
      }
    }

    if (changed) {
      await _prefs?.setString(
        _dlKey(_activeBucketKey),
        jsonEncode(_downloads.map((e) => e.toJson()).toList()),
      );
      notifyListeners();
      onAccountDataMutated?.call();
    }
  }

  /// 一键清空全部本地模组后，同步将下载管理中所有记录的「已安装」标记复位
  Future<void> markAllUninstalled() async {
    bool changed = false;
    for (int i = 0; i < _downloads.length; i++) {
      final old = _downloads[i];
      if (!old.installed) continue;
      _downloads[i] = DownloadedModRecord(
        modId: old.modId,
        fileId: old.fileId,
        modName: old.modName,
        fileName: old.fileName,
        localPath: old.localPath,
        downloadedAt: old.downloadedAt,
        installed: false,
      );
      changed = true;
    }
    if (changed) {
      await _prefs?.setString(
        _dlKey(_activeBucketKey),
        jsonEncode(_downloads.map((e) => e.toJson()).toList()),
      );
      notifyListeners();
      onAccountDataMutated?.call();
    }
  }

  /// 导出当前账号的完整数据快照（用于 WebDAV 云同步与本地 .json 备份文件）
  Map<String, dynamic> exportAccountSnapshot() {
    return {
      'schemaVersion': 1,
      'app': 'StardewNW',
      'accountKey': _activeBucketKey,
      'username': _userProfile.displayAccountLabel,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'favorites': _favorites.values.toList(),
      'history': _history,
      'downloads': _downloads.map((e) => e.toJson()).toList(),
    };
  }

  /// 智能双向合并远端/备份快照到当前账号分仓（取并集去重，保留本机有效文件路径，绝不丢失数据）
  Future<AccountMergeStats> mergeAccountSnapshot(
    Map<String, dynamic> snapshot, {
    bool notifySync = true,
  }) async {
    int addedFav = 0;
    int addedHist = 0;
    int addedDl = 0;

    // 1. 合并收藏清单（按 modId 去重取并集，较新的 savedAt 优胜）
    final remoteFavs = snapshot['favorites'] as List<dynamic>? ?? const [];
    for (final raw in remoteFavs) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      final id = int.tryParse(item['modId']?.toString() ?? '');
      if (id == null || id <= 0) continue;
      if (!_favorites.containsKey(id)) {
        _favorites[id] = item;
        addedFav++;
      } else {
        final localTs = DateTime.tryParse(
          _favorites[id]?['savedAt']?.toString() ?? '',
        );
        final remoteTs = DateTime.tryParse(item['savedAt']?.toString() ?? '');
        if (remoteTs != null &&
            (localTs == null || remoteTs.isAfter(localTs))) {
          _favorites[id] = item;
        }
      }
    }

    // 2. 合并浏览历史（按 modId 去重，保留最近一次访问时间，按时间倒序保留前 100 条）
    final histById = <int, Map<String, dynamic>>{};
    for (final h in _history) {
      final id = int.tryParse(h['modId']?.toString() ?? '');
      if (id != null && id > 0) histById[id] = h;
    }
    final remoteHist = snapshot['history'] as List<dynamic>? ?? const [];
    for (final raw in remoteHist) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      final id = int.tryParse(item['modId']?.toString() ?? '');
      if (id == null || id <= 0) continue;
      if (!histById.containsKey(id)) {
        histById[id] = item;
        addedHist++;
      } else {
        final localTs = DateTime.tryParse(
          histById[id]?['visitedAt']?.toString() ?? '',
        );
        final remoteTs = DateTime.tryParse(item['visitedAt']?.toString() ?? '');
        if (remoteTs != null &&
            (localTs == null || remoteTs.isAfter(localTs))) {
          histById[id] = item;
        }
      }
    }
    final mergedHistory = histById.values.toList()
      ..sort((a, b) {
        final ta = DateTime.tryParse(a['visitedAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final tb = DateTime.tryParse(b['visitedAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return tb.compareTo(ta);
      });
    _history
      ..clear()
      ..addAll(mergedHistory.take(100));

    // 3. 合并下载记录清单（按 modId + fileName 去重；优先保留本机真实存在的压缩包路径）
    final dlByKey = <String, DownloadedModRecord>{};
    for (final d in _downloads) {
      dlByKey[d.syncRecordKey] = d;
    }
    final remoteDls = snapshot['downloads'] as List<dynamic>? ?? const [];
    for (final raw in remoteDls) {
      if (raw is! Map) continue;
      final rec = DownloadedModRecord.fromJson(Map<String, dynamic>.from(raw));
      if (rec.modId <= 0) continue;
      final existing = dlByKey[rec.syncRecordKey];
      if (existing == null) {
        // 跨设备同步过来的记录：若路径在本机不存在，将 localPath 置空以清晰展示“云端同步记录”
        final existsHere =
            rec.localPath.isNotEmpty && File(rec.localPath).existsSync();
        dlByKey[rec.syncRecordKey] = DownloadedModRecord(
          modId: rec.modId,
          fileId: rec.fileId,
          modName: rec.modName,
          fileName: rec.fileName,
          localPath: existsHere ? rec.localPath : '',
          downloadedAt: rec.downloadedAt,
          installed: existsHere ? rec.installed : false,
        );
        addedDl++;
      } else if (rec.downloadedAt.isAfter(existing.downloadedAt)) {
        // 保留本机有效路径，仅更新较新时间戳或缺失的 fileId
        dlByKey[rec.syncRecordKey] = DownloadedModRecord(
          modId: existing.modId,
          fileId: existing.fileId > 0 ? existing.fileId : rec.fileId,
          modName: existing.modName.isNotEmpty ? existing.modName : rec.modName,
          fileName: existing.fileName,
          localPath: existing.localPath,
          downloadedAt: rec.downloadedAt,
          installed: existing.installed,
        );
      }
    }
    final mergedDls = dlByKey.values.toList()
      ..sort((a, b) => b.downloadedAt.compareTo(a.downloadedAt));
    _downloads
      ..clear()
      ..addAll(mergedDls);

    await _persistActiveBucket();
    notifyListeners();
    if (notifySync) {
      onAccountDataMutated?.call();
    }
    return AccountMergeStats(
      addedFavorites: addedFav,
      addedHistory: addedHist,
      addedDownloads: addedDl,
    );
  }
}
