import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/mod_models.dart';

/// 本地配置、N 网账号信息、收藏夹与下载记录持久化管理服务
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
  static const _kFavorites = 'favorite_mods_v1';
  static const _kDownloads = 'downloaded_mods_v1';
  static const _kUserProfile = 'nexus_user_profile_v1';
  static const _kHistory = 'browsing_history_v1';

  SharedPreferences? _prefs;
  AppSettings _settings = const AppSettings();
  NexusUserProfile _userProfile = const NexusUserProfile();
  final Map<int, Map<String, dynamic>> _favorites = {};
  final List<DownloadedModRecord> _downloads = [];
  final List<Map<String, dynamic>> _history = [];

  AppSettings get settings => _settings;
  NexusUserProfile get userProfile => _userProfile;
  List<DownloadedModRecord> get downloads => List.unmodifiable(_downloads);
  List<Map<String, dynamic>> get browsingHistory => List.unmodifiable(_history);

  /// 所有已收藏 MOD 的基本信息列表
  List<Map<String, dynamic>> get favoriteItems =>
      _favorites.values.toList().reversed.toList();

  /// 初始化并从本地磁盘加载设置
  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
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
    );

    final favRaw = _prefs?.getString(_kFavorites);
    if (favRaw != null && favRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(favRaw) as List<dynamic>;
        for (final item in decoded) {
          if (item is Map<String, dynamic> && item['modId'] != null) {
            final id = int.tryParse(item['modId'].toString());
            if (id != null) {
              _favorites[id] = item;
            }
          }
        }
      } catch (_) {}
    }

    final dlRaw = _prefs?.getString(_kDownloads);
    if (dlRaw != null && dlRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(dlRaw) as List<dynamic>;
        _downloads
          ..clear()
          ..addAll(
            decoded
                .whereType<Map<String, dynamic>>()
                .map(DownloadedModRecord.fromJson),
          );
      } catch (_) {}
    }

    final userRaw = _prefs?.getString(_kUserProfile);
    if (userRaw != null && userRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(userRaw);
        if (decoded is Map<String, dynamic>) {
          _userProfile = NexusUserProfile.fromJson(decoded);
        }
      } catch (_) {}
    }

    final histRaw = _prefs?.getString(_kHistory);
    if (histRaw != null && histRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(histRaw) as List<dynamic>;
        _history
          ..clear()
          ..addAll(decoded.whereType<Map<String, dynamic>>());
      } catch (_) {}
    }

    notifyListeners();
  }

  /// 记录一次 MOD 浏览历史（自动去重并置顶，最多保留 80 条）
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
    if (_history.length > 80) {
      _history.removeRange(80, _history.length);
    }
    await _prefs?.setString(_kHistory, jsonEncode(_history));
    notifyListeners();
  }

  /// 清空全部浏览历史
  Future<void> clearBrowsingHistory() async {
    _history.clear();
    await _prefs?.remove(_kHistory);
    notifyListeners();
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
    notifyListeners();
  }

  /// 保存已登录的 Nexus Mods 账号信息，并自动同步会员/免费下载模式
  Future<void> updateUserProfile(
    NexusUserProfile profile, {
    String? apiKey,
  }) async {
    _userProfile = profile;
    await _prefs?.setString(_kUserProfile, jsonEncode(profile.toJson()));
    final nextSettings = _settings.copyWith(
      isPremiumAccount: profile.isPremium,
      nexusApiKey: apiKey ?? _settings.nexusApiKey,
    );
    await updateSettings(nextSettings);
  }

  /// 退出 Nexus Mods 账号登录
  Future<void> logoutUser() async {
    _userProfile = const NexusUserProfile();
    await _prefs?.remove(_kUserProfile);
    await updateSettings(
      _settings.copyWith(isPremiumAccount: false, nexusApiKey: ''),
    );
  }

  /// 检查指定 MOD 是否已收藏
  bool isFavorite(int modId) => _favorites.containsKey(modId);

  /// 切换收藏状态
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
    await _prefs?.setString(_kFavorites, jsonEncode(_favorites.values.toList()));
    notifyListeners();
  }

  /// 添加或更新下载记录
  Future<void> addDownloadRecord(DownloadedModRecord record) async {
    _downloads.removeWhere((r) => r.localPath == record.localPath);
    _downloads.insert(0, record);
    await _prefs?.setString(
      _kDownloads,
      jsonEncode(_downloads.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
  }

  /// 删除单条已完成的下载记录
  Future<void> removeDownloadRecord(String localPath) async {
    _downloads.removeWhere((r) => r.localPath == localPath);
    await _prefs?.setString(
      _kDownloads,
      jsonEncode(_downloads.map((e) => e.toJson()).toList()),
    );
    notifyListeners();
  }

  /// 标记指定下载记录为已安装
  Future<void> markInstalled(String localPath) async {
    final idx = _downloads.indexWhere((r) => r.localPath == localPath);
    if (idx != -1) {
      final old = _downloads[idx];
      _downloads[idx] = DownloadedModRecord(
        modId: old.modId,
        modName: old.modName,
        fileName: old.fileName,
        localPath: old.localPath,
        downloadedAt: old.downloadedAt,
        installed: true,
      );
      await _prefs?.setString(
        _kDownloads,
        jsonEncode(_downloads.map((e) => e.toJson()).toList()),
      );
      notifyListeners();
    }
  }
}
