import 'dart:io';
import 'app_update_service.dart';
import 'settings_service.dart';

/// 单条应用内运行日志（仅存内存，脱敏不含任何密码、Cookie 或 API Key）
class AppLogEntry {
  const AppLogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
  });

  final DateTime timestamp;
  final String level;
  final String tag;
  final String message;

  String formatLine() {
    final h = timestamp.hour.toString().padLeft(2, '0');
    final m = timestamp.minute.toString().padLeft(2, '0');
    final s = timestamp.second.toString().padLeft(2, '0');
    return '[$h:$m:$s][$level][$tag] $message';
  }
}

/// 全局轻量运行日志与脱敏环境诊断报告生成器
class AppLogService {
  AppLogService._();
  static final AppLogService instance = AppLogService._();

  static const int _maxEntries = 150;
  final List<AppLogEntry> _entries = [];

  List<AppLogEntry> get entries => List.unmodifiable(_entries);

  void info(String tag, String message) => _add('INFO', tag, message);
  void warn(String tag, String message) => _add('WARN', tag, message);
  void error(String tag, String message) => _add('ERROR', tag, message);

  void _add(String level, String tag, String message) {
    final safeMsg = _sanitize(message);
    _entries.add(
      AppLogEntry(
        timestamp: DateTime.now(),
        level: level,
        tag: tag,
        message: safeMsg,
      ),
    );
    if (_entries.length > _maxEntries) {
      _entries.removeAt(0);
    }
  }

  void clear() => _entries.clear();

  /// 脱敏过滤，防止日志中意外包含 API Key 或 Cookie 令牌
  String _sanitize(String raw) {
    return raw
        .replaceAll(
          RegExp(r'(apikey|cookie|authorization)\s*[:=]\s*[^\s,;]+',
              caseSensitive: false),
          r'$1=<redacted>',
        )
        .trim();
  }

  /// 生成可直接粘贴到 GitHub Issue 或反馈通道的结构化环境诊断报告
  String buildDiagnosticReport({
    required SettingsService settingsService,
    int maxLogLines = 30,
  }) {
    final s = settingsService.settings;
    final user = settingsService.userProfile;
    final osName = Platform.operatingSystem;
    final osVer = Platform.operatingSystemVersion;

    final buf = StringBuffer()
      ..writeln('### 运行环境信息（自动脱敏收集）')
      ..writeln('- **应用版本**：v${AppUpdateService.currentVersion}')
      ..writeln('- **系统平台**：$osName ($osVer)')
      ..writeln(
        '- **账号模式**：${user.isPremium ? "Premium 会员" : (user.isLoggedIn || user.isWebLoggedIn ? "免费账号（已登录）" : "未登录")}',
      )
      ..writeln('- **自定义代理**：${s.useCustomProxy ? "已开启 (${s.proxyHost}:${s.proxyPort})" : "关闭（走系统默认网络）"}')
      ..writeln('- **Mods 目录已绑定**：${s.gameModsDir.trim().isNotEmpty ? "是" : "否"}')
      ..writeln('- **自动中文翻译**：${s.autoTranslate ? "开启" : "关闭"}');

    if (_entries.isNotEmpty) {
      final recent = _entries.length > maxLogLines
          ? _entries.sublist(_entries.length - maxLogLines)
          : _entries;
      buf
        ..writeln()
        ..writeln('### 最近运行日志（最新 ${recent.length} 条）')
        ..writeln('```text');
      for (final e in recent) {
        buf.writeln(e.formatLine());
      }
      buf.writeln('```');
    } else {
      buf
        ..writeln()
        ..writeln('### 最近运行日志')
        ..writeln('（本次启动暂无异常报错记录）');
    }
    return buf.toString();
  }
}
