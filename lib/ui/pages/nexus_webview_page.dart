import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 内置 N 网网页运行模式
enum NexusWebViewMode {
  /// 登录 N 网账号并持久化 Cookie
  login,

  /// 打开精准文件页并自动定位 `mod-file-download`、拦截真实下载直链与 Cookie
  downloadIntercept,
}

/// 内置网页返回结果
class NexusWebViewResult {
  const NexusWebViewResult({
    this.loggedIn = false,
    this.username,
    this.interceptedDownloadUrl,
    this.cookieHeader,
    this.userAgent,
    this.failureReason,
  });

  final bool loggedIn;
  final String? username;
  final String? interceptedDownloadUrl;
  final String? cookieHeader;
  final String? userAgent;

  /// 静默获取失败原因（例如 cf_challenge / not_logged_in / timeout）
  final String? failureReason;
}

/// App 内置 Nexus Mods 网页容器
class NexusWebViewPage extends StatefulWidget {
  const NexusWebViewPage({
    super.key,
    required this.mode,
    required this.initialUrl,
    required this.title,
  });

  final NexusWebViewMode mode;
  final String initialUrl;
  final String title;

  static bool get isSupportedPlatform => Platform.isAndroid || Platform.isIOS;

  /// 通过 Overlay 真正挂载一个 1x1 透明 WebViewWidget（确保 Android 原生 WebView 处于激活状态），
  /// 在同源、同 TLS 指纹、同 Cookie 环境下直接请求下载直链。
  /// 若无需真人验证且已登录，0 弹窗秒拿直链；否则返回具体失败原因交由弹窗让用户本人验证。
  static Future<NexusWebViewResult> trySilentFetchDownloadUrl({
    required BuildContext context,
    required int modId,
    required int fileId,
    Duration timeout = const Duration(seconds: 9),
  }) async {
    if (!isSupportedPlatform) {
      return const NexusWebViewResult(failureReason: 'unsupported');
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) {
      return const NexusWebViewResult(failureReason: 'no_overlay');
    }

    final completer = Completer<NexusWebViewResult>();
    OverlayEntry? entry;
    bool finished = false;

    void finish(NexusWebViewResult res) {
      if (!finished) {
        finished = true;
        try {
          entry?.remove();
        } catch (_) {}
        completer.complete(res);
      }
    }

    final timer = Timer(
      timeout,
      () => finish(const NexusWebViewResult(failureReason: 'timeout')),
    );

    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'StardewBridge',
        onMessageReceived: (msg) {
          try {
            final data = jsonDecode(msg.message);
            if (data is Map<String, dynamic>) {
              final url = data['url']?.toString() ?? '';
              if (url.startsWith('http')) {
                finish(
                  NexusWebViewResult(
                    interceptedDownloadUrl: url,
                    cookieHeader: data['cookie']?.toString(),
                    userAgent: data['ua']?.toString(),
                  ),
                );
                return;
              }
              finish(
                NexusWebViewResult(
                  failureReason: data['error']?.toString() ?? 'unknown',
                ),
              );
              return;
            }
          } catch (_) {}
          finish(const NexusWebViewResult(failureReason: 'parse_error'));
        },
      );

    ctrl.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: (url) async {
          if (finished) return;
          final lower = url.toLowerCase();
          if (lower.contains('/auth/sign_in') || lower.contains('/login')) {
            finish(const NexusWebViewResult(failureReason: 'not_logged_in'));
            return;
          }
          if (!lower.contains('nexusmods.com')) return;

          // 在真实挂载的同源页面里检测是否遇到真人验证，无验证则直接请求下载直链
          final js = '''
            (async function() {
              try {
                const title = (document.title || '').toLowerCase();
                if (title.includes('just a moment') ||
                    document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
                    document.getElementById('challenge-running')) {
                  StardewBridge.postMessage(JSON.stringify({error: 'cf_challenge'}));
                  return;
                }
                const resp = await fetch('/Core/Libs/Common/Managers/Downloads?GenerateDownloadUrl', {
                  method: 'POST',
                  credentials: 'include',
                  headers: {
                    'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
                    'X-Requested-With': 'XMLHttpRequest'
                  },
                  body: 'fid=$fileId&game_id=1303'
                });
                const rawText = await resp.text();
                if (!resp.ok) {
                  StardewBridge.postMessage(JSON.stringify({error: 'http_' + resp.status}));
                  return;
                }
                let json = null;
                try { json = JSON.parse(rawText); } catch (_) {}
                if (json && json.url && json.url.startsWith('http')) {
                  StardewBridge.postMessage(JSON.stringify({
                    url: json.url,
                    cookie: document.cookie || '',
                    ua: navigator.userAgent || ''
                  }));
                } else {
                  StardewBridge.postMessage(JSON.stringify({error: 'need_manual'}));
                }
              } catch (e) {
                StardewBridge.postMessage(JSON.stringify({error: String(e)}));
              }
            })();
          ''';
          try {
            await ctrl.runJavaScript(js);
          } catch (_) {
            finish(const NexusWebViewResult(failureReason: 'js_error'));
          }
        },
        onWebResourceError: (_) {
          // 忽略非主资源加载失败，等待主页面或超时
        },
      ),
    );

    // 真正挂载到 Overlay 视图树（1x1 不可见且不拦截触摸），激活 Android 原生 WebView 内核
    entry = OverlayEntry(
      builder: (_) => Positioned(
        left: 0,
        top: 0,
        width: 1,
        height: 1,
        child: IgnorePointer(
          child: Opacity(
            opacity: 0.01,
            child: WebViewWidget(controller: ctrl),
          ),
        ),
      ),
    );
    overlay.insert(entry);

    try {
      await ctrl.loadRequest(
        Uri.parse(
          'https://www.nexusmods.com/stardewvalley/mods/$modId?tab=files&file_id=$fileId',
        ),
      );
      return await completer.future;
    } catch (_) {
      finish(const NexusWebViewResult(failureReason: 'load_error'));
      return const NexusWebViewResult(failureReason: 'load_error');
    } finally {
      timer.cancel();
      try {
        entry.remove();
      } catch (_) {}
    }
  }

  /// 判断一个 URL 是否是 N 网真实 MOD 压缩包下载直链
  static bool isNexusDownloadUrl(String url) {
    final lower = url.toLowerCase();
    final uri = Uri.tryParse(lower);
    if (uri == null) return false;
    final host = uri.host;
    final path = uri.path;

    if (host.contains('cf-files.nexusmods.com') ||
        host.contains('supporter-files.nexusmods.com') ||
        host.contains('files.nexusmods.com') ||
        host.contains('nexus-cdn.com')) {
      return true;
    }
    if (path.endsWith('.zip') ||
        path.endsWith('.7z') ||
        path.endsWith('.rar')) {
      return true;
    }
    return false;
  }

  @override
  State<NexusWebViewPage> createState() => _NexusWebViewPageState();
}

class _NexusWebViewPageState extends State<NexusWebViewPage> {
  WebViewController? _controller;
  double _pageProgress = 0;
  bool _intercepted = false;
  bool _sawSignInPage = false;

  @override
  void initState() {
    super.initState();
    if (NexusWebViewPage.isSupportedPlatform) {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onProgress: (p) {
              if (mounted) setState(() => _pageProgress = p / 100.0);
            },
            onPageFinished: (url) async {
              final lower = url.toLowerCase();
              // 下载模式：精准定位新版 N 网 Web Component <mod-file-download>（穿透 Shadow DOM）并居中滚动
              if (widget.mode == NexusWebViewMode.downloadIntercept &&
                  lower.contains('nexusmods.com')) {
                try {
                  await _controller?.runJavaScript('''
                    (function scrollDownloadIntoView() {
                      var tries = 0;
                      var timer = setInterval(function() {
                        tries++;
                        var comp = document.querySelector('mod-file-download');
                        if (comp) {
                          comp.scrollIntoView({behavior: 'smooth', block: 'center'});
                          clearInterval(timer);
                          return;
                        }
                        var btn = document.getElementById('slowDownloadButton');
                        if (btn) {
                          btn.scrollIntoView({behavior: 'smooth', block: 'center'});
                          clearInterval(timer);
                          return;
                        }
                        if (tries >= 12) clearInterval(timer);
                      }, 300);
                    })();
                  ''');
                } catch (_) {}
              }

              if (widget.mode != NexusWebViewMode.login || _intercepted) return;
              if (lower.contains('/auth/sign_in') || lower.contains('/login')) {
                _sawSignInPage = true;
                return;
              }
              if (_sawSignInPage && lower.contains('nexusmods.com')) {
                _intercepted = true;
                String? detectedName;
                try {
                  final raw = await _controller?.runJavaScriptReturningResult(
                    "document.querySelector('[data-testid=\"user-menu\"]')?.innerText || document.querySelector('.username')?.innerText || ''",
                  );
                  final cleaned =
                      raw?.toString().replaceAll('"', '').trim() ?? '';
                  if (cleaned.isNotEmpty && cleaned != 'null') {
                    detectedName = cleaned.split('\n').first.trim();
                  }
                } catch (_) {}
                if (mounted) {
                  Navigator.of(context).pop(
                    NexusWebViewResult(loggedIn: true, username: detectedName),
                  );
                }
              }
            },
            onNavigationRequest: (request) {
              final url = request.url;
              if (widget.mode == NexusWebViewMode.downloadIntercept &&
                  !_intercepted &&
                  NexusWebViewPage.isNexusDownloadUrl(url)) {
                _intercepted = true;
                _captureContextAndPop(url);
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
          ),
        )
        ..loadRequest(Uri.parse(widget.initialUrl));
      _controller = ctrl;
    }
  }

  Future<void> _captureContextAndPop(String downloadUrl) async {
    String? cookie;
    String? ua;
    try {
      final rawCookie =
          await _controller?.runJavaScriptReturningResult('document.cookie');
      final rawUa =
          await _controller?.runJavaScriptReturningResult('navigator.userAgent');
      cookie = _cleanJsString(rawCookie);
      ua = _cleanJsString(rawUa);
    } catch (_) {}
    if (!mounted) return;
    Navigator.of(context).pop(
      NexusWebViewResult(
        interceptedDownloadUrl: downloadUrl,
        cookieHeader: cookie,
        userAgent: ua,
      ),
    );
  }

  String? _cleanJsString(Object? raw) {
    if (raw == null) return null;
    var s = raw.toString().trim();
    if (s == 'null' || s == 'undefined') return null;
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      s = s.substring(1, s.length - 1);
    }
    return s.isEmpty ? null : s;
  }

  @override
  Widget build(BuildContext context) {
    final isLogin = widget.mode == NexusWebViewMode.login;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (isLogin)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop(
                  const NexusWebViewResult(loggedIn: true),
                );
              },
              child: const Text('完成'),
            ),
          IconButton(
            tooltip: '刷新页面',
            icon: const Icon(Icons.refresh_rounded, size: 19),
            onPressed: () => _controller?.reload(),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_pageProgress > 0 && _pageProgress < 1)
            LinearProgressIndicator(value: _pageProgress, minHeight: 2),
          Expanded(
            child: _controller != null
                ? WebViewWidget(
                    controller: _controller!,
                    gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                      Factory<VerticalDragGestureRecognizer>(
                        () => VerticalDragGestureRecognizer(),
                      ),
                    },
                  )
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.web_asset_off_rounded, size: 42),
                          const SizedBox(height: 10),
                          const Text(
                            '当前平台请在系统浏览器中完成操作',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: () => launchUrl(
                              Uri.parse(widget.initialUrl),
                              mode: LaunchMode.externalApplication,
                            ),
                            icon: const Icon(Icons.open_in_browser_rounded),
                            label: const Text('打开浏览器'),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
