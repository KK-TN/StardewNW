import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_log_service.dart';

/// 单条公告模型
class AppAnnouncement {
  const AppAnnouncement({
    required this.id,
    required this.title,
    required this.date,
    required this.tag,
    required this.content,
    this.forcePopup = false,
  });

  final int id;
  final String title;
  final String date;
  final String tag;
  final String content;

  /// 是否强制弹出提醒（默认 false：仅亮小红点不打扰；仅作者显式设为 true 时在未读前自动弹窗一次）
  final bool forcePopup;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'date': date,
        'tag': tag,
        'content': content,
        'forcePopup': forcePopup,
      };

  factory AppAnnouncement.fromJson(Map<String, dynamic> json) {
    return AppAnnouncement(
      id: int.tryParse(json['id']?.toString() ?? '') ?? 0,
      title: (json['title'] ?? '系统公告').toString(),
      date: (json['date'] ?? '').toString(),
      tag: (json['tag'] ?? '公告').toString(),
      content: (json['content'] ?? '').toString(),
      forcePopup: json['forcePopup'] == true,
    );
  }
}

/// 云端动态公告服务（托管在 GitHub 仓库 docs/announcement.json，免发版热更新）
/// 1. 优先拉取 GitHub Raw，失败自动回退 jsDelivr CDN，国内免代理也能快速刷新；
/// 2. 严格遵守不打扰原则：默认仅亮小红点提醒，仅当作者显式配置 forcePopup=true 时自动弹窗一次。
class AnnouncementService extends ChangeNotifier {
  static const _kLastReadId = 'announcement_last_read_id_v1';
  static const _kCachedList = 'announcement_cached_json_v1';

  static const _remoteUrls = [
    'https://raw.githubusercontent.com/KK-TN/StardewNW/main/docs/announcement.json',
    'https://cdn.jsdelivr.net/gh/KK-TN/StardewNW@main/docs/announcement.json',
  ];

  /// 内置首期默认公告（离线首次启动即可直接查看，联网后自动同步最新公告）
  static const AppAnnouncement builtInFirstAnnouncement = AppAnnouncement(
    id: 1,
    title: '🍺 来自鹈鹕镇的一封信 · 农夫入谷须知',
    date: '2026-12-31',
    tag: '入谷须知',
    forcePopup: false,
    content:
        '亲爱的农夫：\n'
        '欢迎来到 星露谷NW！这里是一座为中文星露谷玩家搭建的免费开源 MOD 小屋，希望能帮你省下翻英文、找前置、手动解包的折腾时间。\n\n'
        '• 🌾 永远免费：本项目 100% 开源免费、零广告，若有人向你收费请直接远离；\n'
        '• 💛 尊重作者：所有 MOD 均源自 Nexus Mods 原作者的心血，喜欢某款 MOD 别忘了顺手去原页点个赞；\n'
        '• 📱 双端避坑：手机端装 MOD 记得留意卡片上的「PC+手机 / 仅限 PC」小标签，装大型 MOD 前先备份好你的宝贝农场存档；\n'
        '• 🔒 数据归你：你的账号与收藏完全留在本地，也能在「我的 → 账号数据与云同步」里绑定免费坚果云，电脑和手机随时互通；\n'
        '• 🛠️ 随时呼唤：使用中遇到任何 Bug 或有好点子，直接在「我的 → 反馈 Bug」留言即可，无需注册账号。\n\n'
        '祝你在星露谷丰收满满！🌱',
  );

  final Dio _dio;
  SharedPreferences? _prefs;
  int _lastReadId = 0;
  List<AppAnnouncement> _announcements = [builtInFirstAnnouncement];
  bool _refreshing = false;

  AnnouncementService(this._dio);

  List<AppAnnouncement> get announcements => List.unmodifiable(_announcements);
  bool get isRefreshing => _refreshing;
  int get lastReadId => _lastReadId;

  AppAnnouncement? get latestAnnouncement =>
      _announcements.isNotEmpty ? _announcements.first : null;

  /// 是否存在未读新公告（控制「公告」按钮右上角小红点）
  bool get hasUnread {
    final latest = latestAnnouncement;
    return latest != null && latest.id > _lastReadId;
  }

  /// 是否需要自动强制弹窗（仅当存在未读公告且作者显式标记 forcePopup=true 时返回 true）
  bool get shouldForcePopup {
    final latest = latestAnnouncement;
    return hasUnread && latest != null && latest.forcePopup;
  }

  /// 初始化本地已读状态与缓存公告
  Future<void> init({SharedPreferences? prefsOverride}) async {
    _prefs = prefsOverride ?? await SharedPreferences.getInstance();
    _lastReadId = _prefs?.getInt(_kLastReadId) ?? 0;

    final cachedRaw = _prefs?.getString(_kCachedList);
    if (cachedRaw != null && cachedRaw.isNotEmpty) {
      _applyPayloadJson(cachedRaw);
    }
    notifyListeners();
  }

  /// 后台静默拉取最新云端公告（不阻塞首屏，支持 GitHub Raw + jsDelivr 双源容灾）
  Future<void> refreshInBackground() async {
    if (_refreshing) return;
    _refreshing = true;
    notifyListeners();
    try {
      for (final url in _remoteUrls) {
        try {
          final resp = await _dio.get<String>(
            url,
            options: Options(
              responseType: ResponseType.plain,
              receiveTimeout: const Duration(seconds: 10),
              headers: {'Cache-Control': 'no-cache'},
            ),
          );
          final raw = resp.data;
          if (raw != null && raw.trim().isNotEmpty) {
            final ok = _applyPayloadJson(raw);
            if (ok) {
              await _prefs?.setString(_kCachedList, raw);
              break;
            }
          }
        } catch (_) {
          // 自动尝试下一个备用源
        }
      }
    } catch (e) {
      AppLogService.instance.warn('Announcement', '静默拉取云端公告失败：$e');
    } finally {
      _refreshing = false;
      notifyListeners();
    }
  }

  /// 单元测试辅助方法：直接灌入云端 JSON 测试红点与强弹逻辑
  @visibleForTesting
  bool applyPayloadJsonForTest(String raw) {
    final ok = _applyPayloadJson(raw);
    if (ok) notifyListeners();
    return ok;
  }

  bool _applyPayloadJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      final list = decoded['announcements'] as List<dynamic>? ?? const [];
      final parsed = list
          .whereType<Map<String, dynamic>>()
          .map(AppAnnouncement.fromJson)
          .where((a) => a.id > 0 && a.title.isNotEmpty)
          .toList();
      if (parsed.isEmpty) return false;
      parsed.sort((a, b) => b.id.compareTo(a.id));
      _announcements = parsed;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 标记当前最新公告已读，立即熄灭小红点
  Future<void> markLatestRead() async {
    final latest = latestAnnouncement;
    if (latest == null) return;
    if (latest.id > _lastReadId) {
      _lastReadId = latest.id;
      await _prefs?.setInt(_kLastReadId, _lastReadId);
      notifyListeners();
    }
  }
}
