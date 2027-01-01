import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/mod_models.dart';

/// 跨平台系统代理自动检测与全局 HTTP 代理接管服务：
/// 解决 Windows 桌面端开启「系统代理（非 TUN 模式）」时，Dart HttpClient 默认不读 Windows 注册表代理
/// 导致翻译超时、下载更新超时、MOD 图片加载失败的问题。
class SystemProxyService {
  static String? _cachedWindowsProxy;
  static DateTime? _lastProbeTime;
  static AppSettings _activeSettings = const AppSettings();

  /// 解析 Windows 注册表 `ProxyServer` 字符串为 `host:port`（兼容单地址与分协议格式）
  @visibleForTesting
  static String? parseWindowsProxyServer(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 形式 1：分协议格式，例如 "http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7891"
    if (trimmed.contains('=')) {
      String? httpsVal;
      String? httpVal;
      for (final part in trimmed.split(';')) {
        final idx = part.indexOf('=');
        if (idx <= 0) continue;
        final scheme = part.substring(0, idx).trim().toLowerCase();
        final addr = part.substring(idx + 1).trim();
        if (scheme == 'https' && addr.isNotEmpty) {
          httpsVal = addr;
        } else if (scheme == 'http' && addr.isNotEmpty) {
          httpVal = addr;
        }
      }
      trimmed = httpsVal ?? httpVal ?? '';
      if (trimmed.isEmpty) return null;
    }

    // 形式 2：带协议前缀，例如 "http://127.0.0.1:65532" 或 "https://127.0.0.1:7890/"
    trimmed = trimmed
        .replaceFirst(RegExp(r'^https?://', caseSensitive: false), '')
        .replaceFirst(RegExp(r'/+$'), '')
        .trim();

    if (trimmed.isEmpty || !trimmed.contains(':')) return null;
    return trimmed;
  }

  /// 探测当前 Windows 系统代理（若系统已开启 ProxyEnable=1 则返回 `host:port`，否则返回 null）
  /// 带 10 秒轻量缓存，支持运行中切换代理软件后自动刷新生效。
  static String? detectWindowsSystemProxy({bool forceRefresh = false}) {
    if (!Platform.isWindows) return null;
    final now = DateTime.now();
    if (!forceRefresh &&
        _lastProbeTime != null &&
        now.difference(_lastProbeTime!).inSeconds < 10) {
      return _cachedWindowsProxy;
    }
    _lastProbeTime = now;

    // 1. 先检查进程环境变量（如手动配置了 HTTPS_PROXY / HTTP_PROXY）
    final envProxy = Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['https_proxy'] ??
        Platform.environment['HTTP_PROXY'] ??
        Platform.environment['http_proxy'];
    if (envProxy != null && envProxy.trim().isNotEmpty) {
      final parsed = parseWindowsProxyServer(envProxy);
      if (parsed != null) {
        _cachedWindowsProxy = parsed;
        return parsed;
      }
    }

    // 2. 读取 Windows 注册表 Internet Settings 的 ProxyEnable 与 ProxyServer
    try {
      const regKey =
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
      final enableRes = Process.runSync(
        'reg.exe',
        ['query', regKey, '/v', 'ProxyEnable'],
      );
      if (enableRes.exitCode != 0) {
        _cachedWindowsProxy = null;
        return null;
      }
      final enableOut = enableRes.stdout.toString();
      final enabled = RegExp(r'ProxyEnable\s+REG_DWORD\s+0x0*1\b',
              caseSensitive: false)
          .hasMatch(enableOut);
      if (!enabled) {
        _cachedWindowsProxy = null;
        return null;
      }

      final serverRes = Process.runSync(
        'reg.exe',
        ['query', regKey, '/v', 'ProxyServer'],
      );
      if (serverRes.exitCode != 0) {
        _cachedWindowsProxy = null;
        return null;
      }
      final serverOut = serverRes.stdout.toString();
      final m = RegExp(r'ProxyServer\s+REG_SZ\s+(.+)', caseSensitive: false)
          .firstMatch(serverOut);
      if (m == null) {
        _cachedWindowsProxy = null;
        return null;
      }
      _cachedWindowsProxy = parseWindowsProxyServer(m.group(1)!);
      return _cachedWindowsProxy;
    } catch (_) {
      _cachedWindowsProxy = null;
      return null;
    }
  }

  /// 计算当前生效的代理配置（返回 Dart HttpClient.findProxy 字符串）
  /// 优先级：用户手动自定义代理 > Windows 自动检测的系统代理 > DIRECT 直连
  static String resolveProxyRule(AppSettings settings, {bool forceRefresh = false}) {
    if (settings.useCustomProxy &&
        settings.proxyHost.trim().isNotEmpty &&
        settings.proxyPort.trim().isNotEmpty) {
      return 'PROXY ${settings.proxyHost.trim()}:${settings.proxyPort.trim()}; DIRECT';
    }
    if (Platform.isWindows) {
      final sysProxy = detectWindowsSystemProxy(forceRefresh: forceRefresh);
      if (sysProxy != null && sysProxy.isNotEmpty) {
        return 'PROXY $sysProxy; DIRECT';
      }
    }
    return 'DIRECT';
  }

  /// 对某个 URI 计算代理规则（本机回环地址始终直连，外网自动走生效代理）
  static String findProxyForUri(Uri uri, AppSettings settings) {
    final host = uri.host.toLowerCase();
    if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
      return 'DIRECT';
    }
    return resolveProxyRule(settings);
  }

  /// 更新全局 HttpOverrides（让 CachedNetworkImage 与全部 Dart HttpClient 自动走代理）
  static void applyGlobalOverrides(AppSettings settings) {
    _activeSettings = settings;
    if (Platform.isWindows) {
      detectWindowsSystemProxy(forceRefresh: true);
    }
    HttpOverrides.global = _StardewHttpOverrides();
  }
}

class _StardewHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (uri) =>
        SystemProxyService.findProxyForUri(uri, SystemProxyService._activeSettings);
    return client;
  }
}
