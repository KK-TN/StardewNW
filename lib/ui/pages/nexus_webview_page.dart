import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../main.dart';
import '../../models/mod_models.dart';
import '../../services/app_log_service.dart';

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

  /// 静默获取失败原因（例如 cf_challenge / not_logged_in / timeout / http_429 / need_manual）
  final String? failureReason;
}

/// Android 后台同源静默下载会话保活管理器：
/// 避免每次点击下载都从头冷加载充满广告与大图的重型 MOD 详情页导致超时误弹窗。
/// 首次热身极轻量同源页后保持活跃（空闲 5 分钟自动销毁释放内存），后续连续下载直接 1 次 POST 0.5 秒出直链。
class _AndroidSilentNexusSession {
  static const String _lightweightOriginUrl =
      'https://www.nexusmods.com/stardewvalley/about';

  static WebViewController? _controller;
  static OverlayEntry? _entry;
  static bool _originReady = false;
  static Timer? _idleTimer;
  static int _reqSeq = 0;
  static Completer<NexusWebViewResult>? _pendingCompleter;
  static Completer<ModEndorseResult>? _pendingEndorseCompleter;
  static bool _pendingEndorseTarget = true;
  static int? _pendingReqId;
  static Future<void> Function(WebViewController ctrl, bool allowDefer)?
      _pendingDispatcher;
  static bool _probeSentForCurrentLoad = false;
  static Future<void> _serialLock = Future.value();

  /// 主动销毁缓存会话（退出/切换登录或遇到异常/CF 质询时重置）
  static void reset() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _originReady = false;
    _probeSentForCurrentLoad = false;
    _pendingReqId = null;
    _pendingDispatcher = null;
    try {
      _entry?.remove();
    } catch (_) {}
    _entry = null;
    _controller = null;
  }

  static void _bumpIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(minutes: 5), reset);
  }

  static void _completePending(NexusWebViewResult res) {
    final c = _pendingCompleter;
    _pendingCompleter = null;
    _pendingReqId = null;
    _pendingDispatcher = null;
    if (c != null && !c.isCompleted) {
      c.complete(res);
    }
  }

  static void _completePendingEndorse(ModEndorseResult res) {
    final c = _pendingEndorseCompleter;
    _pendingEndorseCompleter = null;
    _pendingReqId = null;
    _pendingDispatcher = null;
    if (c != null && !c.isCompleted) {
      c.complete(res);
    }
  }

  static bool get _hasActivePending =>
      (_pendingCompleter != null && !_pendingCompleter!.isCompleted) ||
      (_pendingEndorseCompleter != null &&
          !_pendingEndorseCompleter!.isCompleted);

  static Future<NexusWebViewResult> fetchDownloadUrl({
    required BuildContext context,
    required int fileId,
    Duration coldTimeout = const Duration(seconds: 16),
    Duration warmTimeout = const Duration(seconds: 9),
  }) {
    final fallbackOverlay = Overlay.maybeOf(context);
    // 串行化多次快速点击，避免并发共用桥接通道互相覆盖
    final resultCompleter = Completer<NexusWebViewResult>();
    _serialLock = _serialLock.catchError((_) {}).then((_) async {
      try {
        final res = await _runSingleFetch(
          fallbackOverlay: fallbackOverlay,
          fileId: fileId,
          coldTimeout: coldTimeout,
          warmTimeout: warmTimeout,
        );
        resultCompleter.complete(res);
      } catch (e) {
        resultCompleter.complete(
          NexusWebViewResult(failureReason: 'session_err:$e'),
        );
      }
    });
    return resultCompleter.future;
  }

  /// 复用保活同源 WebView 直接同步点赞 / 取消赞到原 N 网作者 MOD（免 API Key）
  static Future<ModEndorseResult> endorseMod({
    required BuildContext context,
    required int modId,
    required String modUid,
    required bool endorse,
    Duration coldTimeout = const Duration(seconds: 16),
    Duration warmTimeout = const Duration(seconds: 10),
  }) {
    final fallbackOverlay = Overlay.maybeOf(context);
    final resultCompleter = Completer<ModEndorseResult>();
    _serialLock = _serialLock.catchError((_) {}).then((_) async {
      try {
        final res = await _runSingleEndorse(
          fallbackOverlay: fallbackOverlay,
          modId: modId,
          modUid: modUid,
          endorse: endorse,
          coldTimeout: coldTimeout,
          warmTimeout: warmTimeout,
        );
        resultCompleter.complete(res);
      } catch (e) {
        resultCompleter.complete(
          ModEndorseResult.fromRawError(
            e.toString(),
            targetEndorse: endorse,
          ),
        );
      }
    });
    return resultCompleter.future;
  }

  /// 统一创建并挂载 1x1 隐藏同源 WebView（同时服务静默下载与同步点赞）
  static Future<void> _mountColdSession(OverlayState overlay) async {
    _probeSentForCurrentLoad = false;

    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'StardewBridge',
        onMessageReceived: (msg) {
          try {
            final data = jsonDecode(msg.message);
            if (data is Map<String, dynamic>) {
              final respReqId = int.tryParse(
                data['reqId']?.toString() ?? '',
              );
              if (respReqId != null &&
                  _pendingReqId != null &&
                  respReqId != _pendingReqId) {
                return;
              }
              if (data['defer'] == true) {
                // 提前探测时页面尚未就绪，等待 onPageFinished 兜底
                _probeSentForCurrentLoad = false;
                return;
              }

              // 1. 若当前挂起的是「同步点赞」任务
              if (_pendingEndorseCompleter != null &&
                  !_pendingEndorseCompleter!.isCompleted) {
                final target = _pendingEndorseTarget;
                if (data['endorseOk'] == true) {
                  _originReady = true;
                  _bumpIdleTimer();
                  _completePendingEndorse(
                    ModEndorseResult(
                      success: true,
                      endorsed: target,
                      message: target
                          ? '已点赞并同步至 N 网原作者！感谢支持作者创作 👍'
                          : '已取消对该 MOD 的点赞。',
                    ),
                  );
                  return;
                }
                final err = data['error']?.toString() ?? 'unknown';
                AppLogService.instance.warn(
                  'SilentEndorse',
                  'Android 同步点赞未成功（reason=$err, target=$target）',
                );
                if (err == 'cf_challenge' ||
                    err == 'not_logged_in' ||
                    err == 'http_401' ||
                    err == 'http_403') {
                  reset();
                } else {
                  _originReady = true;
                  _bumpIdleTimer();
                }
                _completePendingEndorse(
                  ModEndorseResult.fromRawError(err, targetEndorse: target),
                );
                return;
              }

              // 2. 否则为「静默取下载直链」任务
              final url = data['url']?.toString() ?? '';
              if (url.startsWith('http')) {
                _originReady = true;
                _bumpIdleTimer();
                _completePending(
                  NexusWebViewResult(
                    interceptedDownloadUrl: url,
                    cookieHeader: data['cookie']?.toString(),
                    userAgent: data['ua']?.toString(),
                  ),
                );
                return;
              }
              final err = data['error']?.toString() ?? 'unknown';
              AppLogService.instance.warn(
                'SilentDownload',
                'Android 静默取直链未命中（reason=$err）',
              );
              if (err == 'cf_challenge' ||
                  err == 'not_logged_in' ||
                  err == 'http_401' ||
                  err == 'http_403') {
                reset();
              } else {
                _originReady = true;
                _bumpIdleTimer();
              }
              _completePending(NexusWebViewResult(failureReason: err));
              return;
            }
          } catch (_) {}
          if (_pendingEndorseCompleter != null &&
              !_pendingEndorseCompleter!.isCompleted) {
            _completePendingEndorse(
              ModEndorseResult.fromRawError(
                'parse_error',
                targetEndorse: _pendingEndorseTarget,
              ),
            );
          } else {
            _completePending(
              const NexusWebViewResult(failureReason: 'parse_error'),
            );
          }
        },
      );

    ctrl.setNavigationDelegate(
      NavigationDelegate(
        onProgress: (progress) async {
          // 进度达到 65% 即提前尝试同源探测，不等第三方广告图片拖慢加载
          if (progress < 65 ||
              _probeSentForCurrentLoad ||
              !_hasActivePending ||
              _pendingDispatcher == null) {
            return;
          }
          _probeSentForCurrentLoad = true;
          await _pendingDispatcher!(ctrl, true);
        },
        onPageFinished: (url) async {
          if (!_hasActivePending) return;
          final lower = url.toLowerCase();
          if (lower.contains('/auth/sign_in') || lower.contains('/login')) {
            reset();
            if (_pendingEndorseCompleter != null &&
                !_pendingEndorseCompleter!.isCompleted) {
              _completePendingEndorse(
                ModEndorseResult.fromRawError(
                  'not_logged_in',
                  targetEndorse: _pendingEndorseTarget,
                ),
              );
            } else {
              _completePending(
                const NexusWebViewResult(failureReason: 'not_logged_in'),
              );
            }
            return;
          }
          if (!lower.contains('nexusmods.com')) return;
          if (_probeSentForCurrentLoad || _pendingDispatcher == null) return;
          _probeSentForCurrentLoad = true;
          await _pendingDispatcher!(ctrl, false);
        },
        onWebResourceError: (_) {
          // 忽略第三方广告或非主资源的错误，等待主文档就绪或超时
        },
      ),
    );

    final entry = OverlayEntry(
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
    _controller = ctrl;
    _entry = entry;
    overlay.insert(entry);
    await ctrl.loadRequest(Uri.parse(_lightweightOriginUrl));
  }

  static Future<NexusWebViewResult> _runSingleFetch({
    required OverlayState? fallbackOverlay,
    required int fileId,
    required Duration coldTimeout,
    required Duration warmTimeout,
  }) async {
    final overlay = rootNavigatorKey.currentState?.overlay ?? fallbackOverlay;
    if (overlay == null) {
      return const NexusWebViewResult(failureReason: 'no_overlay');
    }

    final reqId = ++_reqSeq;
    final completer = Completer<NexusWebViewResult>();
    Future<void> dispatcher(WebViewController c, bool allowDefer) =>
        _dispatchFetchJs(c, reqId: reqId, fileId: fileId, allowDefer: allowDefer);

    final isWarm = _controller != null && _entry != null && _originReady;
    final effectiveTimeout = isWarm ? warmTimeout : coldTimeout;

    final timer = Timer(effectiveTimeout, () {
      AppLogService.instance.warn(
        'SilentDownload',
        'Android 静默取直链超时（warm=$isWarm, ${effectiveTimeout.inSeconds}s, fileId=$fileId）',
      );
      if (!isWarm) {
        reset();
      }
      _completePending(const NexusWebViewResult(failureReason: 'timeout'));
    });

    try {
      if (isWarm) {
        // 已热身同源会话：0 毫秒跳过网页加载，直接发起同源下载直链请求
        _pendingCompleter = completer;
        _pendingReqId = reqId;
        _pendingDispatcher = dispatcher;
        _bumpIdleTimer();
        await dispatcher(_controller!, false);
      } else {
        // 冷启动：挂载 1x1 隐藏同源 WebView 到根 Overlay 并加载极轻量同源页
        reset();
        _pendingCompleter = completer;
        _pendingReqId = reqId;
        _pendingDispatcher = dispatcher;
        await _mountColdSession(overlay);
      }

      final res = await completer.future;
      // 热身会话若因网络闪断/Cookie 失效报异常，主动清掉会话，避免下次继续用坏会话
      if (isWarm && res.interceptedDownloadUrl == null) {
        final r = res.failureReason ?? '';
        if (r == 'timeout' ||
            r == 'cf_challenge' ||
            r == 'not_logged_in' ||
            r == 'http_401' ||
            r == 'http_403' ||
            r == 'js_error') {
          reset();
        }
      }
      return res;
    } catch (e) {
      reset();
      _completePending(NexusWebViewResult(failureReason: 'load_error:$e'));
      return NexusWebViewResult(failureReason: 'load_error:$e');
    } finally {
      timer.cancel();
    }
  }

  static Future<ModEndorseResult> _runSingleEndorse({
    required OverlayState? fallbackOverlay,
    required int modId,
    required String modUid,
    required bool endorse,
    required Duration coldTimeout,
    required Duration warmTimeout,
  }) async {
    final overlay = rootNavigatorKey.currentState?.overlay ?? fallbackOverlay;
    if (overlay == null) {
      return ModEndorseResult.fromRawError('no_overlay', targetEndorse: endorse);
    }

    final reqId = ++_reqSeq;
    final completer = Completer<ModEndorseResult>();
    Future<void> dispatcher(WebViewController c, bool allowDefer) =>
        _dispatchEndorseJs(
          c,
          reqId: reqId,
          modId: modId,
          modUid: modUid,
          endorse: endorse,
          allowDefer: allowDefer,
        );

    final isWarm = _controller != null && _entry != null && _originReady;
    final effectiveTimeout = isWarm ? warmTimeout : coldTimeout;

    final timer = Timer(effectiveTimeout, () {
      AppLogService.instance.warn(
        'SilentEndorse',
        'Android 同步点赞超时（warm=$isWarm, ${effectiveTimeout.inSeconds}s, modId=$modId）',
      );
      if (!isWarm) {
        reset();
      }
      _completePendingEndorse(
        ModEndorseResult(
          success: false,
          endorsed: !endorse,
          errorCode: 'timeout',
          message: '同步点赞超时，请检查网络或代理后重试。',
        ),
      );
    });

    try {
      if (isWarm) {
        _pendingEndorseCompleter = completer;
        _pendingEndorseTarget = endorse;
        _pendingReqId = reqId;
        _pendingDispatcher = dispatcher;
        _bumpIdleTimer();
        await dispatcher(_controller!, false);
      } else {
        reset();
        _pendingEndorseCompleter = completer;
        _pendingEndorseTarget = endorse;
        _pendingReqId = reqId;
        _pendingDispatcher = dispatcher;
        await _mountColdSession(overlay);
      }

      final res = await completer.future;
      if (isWarm && !res.success) {
        final code = res.errorCode ?? '';
        if (code == 'timeout' ||
            code == 'cf_challenge' ||
            code == 'not_logged_in') {
          reset();
        }
      }
      return res;
    } catch (e) {
      reset();
      final errRes =
          ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse);
      _completePendingEndorse(errRes);
      return errRes;
    } finally {
      timer.cancel();
    }
  }

  static Future<void> _dispatchEndorseJs(
    WebViewController ctrl, {
    required int reqId,
    required int modId,
    required String modUid,
    required bool endorse,
    bool allowDefer = false,
  }) async {
    final js = NexusWebViewPage.buildEndorseJsScript(
      reqId: reqId,
      modId: modId,
      modUid: modUid,
      endorse: endorse,
      allowDefer: allowDefer,
      postMessageExpr: 'StardewBridge.postMessage(JSON.stringify(obj))',
    );
    try {
      await ctrl.runJavaScript(js);
    } catch (_) {
      if (!allowDefer) {
        _completePendingEndorse(
          ModEndorseResult.fromRawError('js_error', targetEndorse: endorse),
        );
      } else {
        _probeSentForCurrentLoad = false;
      }
    }
  }

  static Future<void> _dispatchFetchJs(
    WebViewController ctrl, {
    required int reqId,
    required int fileId,
    bool allowDefer = false,
  }) async {
    final js = '''
      (async function() {
        const reqId = $reqId;
        function reply(obj) {
          try {
            obj.reqId = reqId;
            StardewBridge.postMessage(JSON.stringify(obj));
          } catch (_) {}
        }
        try {
          const host = (location.hostname || '').toLowerCase();
          if (!host.includes('nexusmods.com')) {
            if ($allowDefer) { reply({ defer: true }); return; }
            reply({ error: 'wrong_origin' });
            return;
          }
          const path = (location.pathname || '').toLowerCase();
          if (path.includes('/auth/sign_in') || path.includes('/login')) {
            reply({ error: 'not_logged_in' });
            return;
          }
          const title = (document.title || '').toLowerCase();
          const hasCf = title.includes('just a moment') ||
              !!document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
              !!document.querySelector('.cf-turnstile') ||
              !!document.getElementById('challenge-running');
          if (hasCf) {
            reply({ error: 'cf_challenge' });
            return;
          }
          if ($allowDefer && document.readyState === 'loading') {
            reply({ defer: true });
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
            if (resp.status === 401) {
              reply({ error: 'not_logged_in' });
            } else if (resp.status === 403) {
              const l = rawText.toLowerCase();
              reply({ error: (l.includes('cloudflare') || l.includes('just a moment')) ? 'cf_challenge' : 'http_403' });
            } else {
              reply({ error: 'http_' + resp.status });
            }
            return;
          }
          let json = null;
          try { json = JSON.parse(rawText); } catch (_) {}
          if (json && json.url && json.url.startsWith('http')) {
            reply({
              url: json.url,
              cookie: document.cookie || '',
              ua: navigator.userAgent || ''
            });
            return;
          }
          const lowerTxt = rawText.toLowerCase();
          if (lowerTxt.includes('log in') || lowerTxt.includes('sign in') || lowerTxt.includes('logged in')) {
            reply({ error: 'not_logged_in' });
          } else if (lowerTxt.includes('cloudflare') || lowerTxt.includes('just a moment')) {
            reply({ error: 'cf_challenge' });
          } else {
            reply({ error: 'need_manual' });
          }
        } catch (e) {
          reply({ error: String(e) });
        }
      })();
    ''';
    try {
      await ctrl.runJavaScript(js);
    } catch (_) {
      if (!allowDefer) {
        _completePending(const NexusWebViewResult(failureReason: 'js_error'));
      } else {
        _probeSentForCurrentLoad = false;
      }
    }
  }
}

/// App 内置 Nexus Mods 网页容器
class NexusWebViewPage extends StatefulWidget {
  const NexusWebViewPage({
    super.key,
    required this.mode,
    required this.initialUrl,
    required this.title,
    this.fileId,
  });

  final NexusWebViewMode mode;
  final String initialUrl;
  final String title;

  /// 下载接管模式下的文件 ID：用于弹窗内无真人验证时自动合法补探直链并无缝拦截 `Slow Download`
  final int? fileId;

  static bool get isSupportedPlatform => Platform.isAndroid || Platform.isIOS;

  /// 重置后台同源静默下载会话（登录切换/退出后调用）
  static void resetSilentSession() => _AndroidSilentNexusSession.reset();

  /// 通过根 Overlay 复用 1x1 透明同源 WebView，在同源、同 TLS 指纹、同 Cookie 环境下秒拿下载直链。
  /// 若遇 Cloudflare 真人验证或登录失效，绝不绕过，直接返回精准原因交由弹窗让用户本人操作。
  static Future<NexusWebViewResult> trySilentFetchDownloadUrl({
    required BuildContext context,
    required int modId,
    required int fileId,
    Duration timeout = const Duration(seconds: 16),
  }) async {
    if (!isSupportedPlatform) {
      return const NexusWebViewResult(failureReason: 'unsupported');
    }
    return _AndroidSilentNexusSession.fetchDownloadUrl(
      context: context,
      fileId: fileId,
      coldTimeout: timeout,
    );
  }

  /// 通过根 Overlay 复用 1x1 透明同源 WebView，在同源、同 TLS 指纹、同 Cookie 环境下直接同步点赞到 N 网
  static Future<ModEndorseResult> trySilentEndorseMod({
    required BuildContext context,
    required int modId,
    required String modUid,
    required bool endorse,
    Duration timeout = const Duration(seconds: 16),
  }) async {
    if (!isSupportedPlatform) {
      return ModEndorseResult.fromRawError(
        'unsupported',
        targetEndorse: endorse,
      );
    }
    return _AndroidSilentNexusSession.endorseMod(
      context: context,
      modId: modId,
      modUid: modUid,
      endorse: endorse,
      coldTimeout: timeout,
    );
  }

  /// 生成双端共享的同源 N 网点赞同步 JS 脚本：
  /// 优先调用 Nexus Mods 官方 v2 GraphQL Mutation（经实测支持 nexusmods.com CORS + Cookie），
  /// 若缺少 modUid 或非业务错误则自动兜底同源表单接口 `/Core/Libs/Common/Managers/Mods?Endorse`。
  static String buildEndorseJsScript({
    required int reqId,
    required int modId,
    required String modUid,
    required bool endorse,
    required String postMessageExpr,
    bool allowDefer = false,
  }) {
    final safeUid = jsonEncode(modUid.trim());
    final gqlMutation = endorse
        ? 'mutation EndorseMod(\$uid: ID!) { createModEndorsement(modUid: \$uid) { success } }'
        : 'mutation AbstainMod(\$uid: ID!) { abstainFromModEndorsement(modUid: \$uid) { success } }';
    final safeMutation = jsonEncode(gqlMutation);
    final gqlField =
        endorse ? 'createModEndorsement' : 'abstainFromModEndorsement';
    final positiveFlag = endorse ? 1 : 0;

    return '''
      (async function() {
        const reqId = $reqId;
        const modUid = $safeUid;
        const wantEndorse = $endorse;
        function reply(obj) {
          try {
            obj.reqId = reqId;
            $postMessageExpr;
          } catch (_) {}
        }
        try {
          const host = (location.hostname || '').toLowerCase();
          if (!host.includes('nexusmods.com')) {
            if ($allowDefer) { reply({ defer: true }); return; }
            reply({ endorseOk: false, error: 'wrong_origin' });
            return;
          }
          const path = (location.pathname || '').toLowerCase();
          if (path.includes('/auth/sign_in') || path.includes('/login')) {
            reply({ endorseOk: false, error: 'not_logged_in' });
            return;
          }
          const title = (document.title || '').toLowerCase();
          const hasCf = title.includes('just a moment') ||
              !!document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
              !!document.querySelector('.cf-turnstile') ||
              !!document.getElementById('challenge-running');
          if (hasCf) {
            reply({ endorseOk: false, error: 'cf_challenge' });
            return;
          }
          if ($allowDefer && document.readyState === 'loading') {
            reply({ defer: true });
            return;
          }

          let gqlErrText = '';
          // 通道 1：优先使用官方 v2 GraphQL Mutation（携带同源登录态 Cookie）
          if (modUid && modUid.length > 0) {
            try {
              const gResp = await fetch('https://api.nexusmods.com/v2/graphql', {
                method: 'POST',
                credentials: 'include',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                  query: $safeMutation,
                  variables: { uid: modUid }
                })
              });
              const gText = await gResp.text();
              if (gResp.status === 401) {
                reply({ endorseOk: false, error: 'not_logged_in' });
                return;
              }
              let gJson = null;
              try { gJson = JSON.parse(gText); } catch (_) {}
              if (gJson && gJson.data && gJson.data.$gqlField && gJson.data.$gqlField.success === true) {
                reply({ endorseOk: true });
                return;
              }
              if (gJson && Array.isArray(gJson.errors) && gJson.errors.length > 0) {
                const e0 = gJson.errors[0] || {};
                const code = (e0.extensions && e0.extensions.code) ? String(e0.extensions.code) : '';
                const msg = e0.message ? String(e0.message) : '';
                gqlErrText = (code && msg && !msg.includes(code)) ? (code + ': ' + msg) : (msg || code);
                const gl = gqlErrText.toLowerCase();
                if ((wantEndorse && gl.includes('already endorsed')) ||
                    (!wantEndorse && gl.includes('already abstained'))) {
                  reply({ endorseOk: true });
                  return;
                }
                if (gl.includes('not_downloaded') || gl.includes('download') ||
                    gl.includes('too_soon') || gl.includes('15 minute') ||
                    gl.includes('own_mod') || gl.includes('own file') ||
                    gl.includes('unauthenticated') || gl.includes('logged in') ||
                    gl.includes('sign in')) {
                  reply({ endorseOk: false, error: gqlErrText });
                  return;
                }
              }
            } catch (ge) {
              gqlErrText = String(ge);
            }
          }

          // 通道 2：兜底传统同源接口 /Core/Libs/Common/Managers/Mods?Endorse
          const resp = await fetch('/Core/Libs/Common/Managers/Mods?Endorse', {
            method: 'POST',
            credentials: 'include',
            headers: {
              'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
              'X-Requested-With': 'XMLHttpRequest'
            },
            body: 'game_id=1303&mod_id=$modId&positive=$positiveFlag'
          });
          const rawText = await resp.text();
          if (!resp.ok) {
            if (resp.status === 401) {
              reply({ endorseOk: false, error: 'not_logged_in' });
            } else if (resp.status === 403) {
              const l = rawText.toLowerCase();
              reply({ endorseOk: false, error: (l.includes('cloudflare') || l.includes('just a moment')) ? 'cf_challenge' : (gqlErrText || 'http_403') });
            } else {
              reply({ endorseOk: false, error: gqlErrText || ('http_' + resp.status) });
            }
            return;
          }
          let json = null;
          try { json = JSON.parse(rawText); } catch (_) {}
          if (json) {
            const st = String(json.status || '').toLowerCase();
            if (json.status === true || st === 'endorsed' || st === 'abstained' || st === 'ok' || st === 'success') {
              reply({ endorseOk: true });
              return;
            }
            const errMsg = String(json.message || json.error || '');
            const el = errMsg.toLowerCase();
            if ((wantEndorse && el.includes('already endorsed')) ||
                (!wantEndorse && el.includes('already abstained'))) {
              reply({ endorseOk: true });
              return;
            }
            if (errMsg) {
              reply({ endorseOk: false, error: errMsg });
              return;
            }
          }
          const lowerTxt = rawText.toLowerCase();
          if (lowerTxt.includes('log in') || lowerTxt.includes('sign in') || lowerTxt.includes('logged in')) {
            reply({ endorseOk: false, error: 'not_logged_in' });
          } else if (lowerTxt.includes('cloudflare') || lowerTxt.includes('just a moment')) {
            reply({ endorseOk: false, error: 'cf_challenge' });
          } else {
            reply({ endorseOk: false, error: gqlErrText || 'endorse_failed' });
          }
        } catch (e) {
          reply({ endorseOk: false, error: String(e) });
        }
      })();
    ''';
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
  String? _statusTip;

  @override
  void initState() {
    super.initState();
    if (widget.mode == NexusWebViewMode.downloadIntercept) {
      _statusTip = '正在加载 N 网页面；若出现真人验证请手动勾选，若无验证将自动接管下载';
    }
    if (NexusWebViewPage.isSupportedPlatform) {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..addJavaScriptChannel(
          'StardewPopupBridge',
          onMessageReceived: (msg) {
            if (_intercepted) return;
            try {
              final data = jsonDecode(msg.message);
              if (data is! Map<String, dynamic>) return;
              final type = data['type']?.toString();
              if (type == 'download_url') {
                final url = data['url']?.toString() ?? '';
                if (url.startsWith('http')) {
                  _intercepted = true;
                  final cookie = data['cookie']?.toString();
                  final ua = data['ua']?.toString();
                  if (mounted) {
                    Navigator.of(context).pop(
                      NexusWebViewResult(
                        interceptedDownloadUrl: url,
                        cookieHeader:
                            (cookie != null && cookie.isNotEmpty) ? cookie : null,
                        userAgent: (ua != null && ua.isNotEmpty) ? ua : null,
                      ),
                    );
                  }
                }
              } else if (type == 'status' && mounted) {
                setState(() {
                  _statusTip = data['msg']?.toString();
                });
              }
            } catch (_) {}
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onProgress: (p) {
              if (mounted) setState(() => _pageProgress = p / 100.0);
            },
            onPageFinished: (url) async {
              final lower = url.toLowerCase();
              // 下载模式：检测有无 CF 真人验证 -> 无验证则合法补探直链 + Hook fetch + 柔和定位下载按钮
              if (widget.mode == NexusWebViewMode.downloadIntercept &&
                  !_intercepted &&
                  lower.contains('nexusmods.com')) {
                final fid = widget.fileId ?? 0;
                try {
                  await _controller?.runJavaScript('''
                    (function hookPopupDownload() {
                      function send(obj) {
                        try { StardewPopupBridge.postMessage(JSON.stringify(obj)); } catch (_) {}
                      }
                      const title = (document.title || '').toLowerCase();
                      const hasCf = title.includes('just a moment') ||
                          !!document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
                          !!document.querySelector('.cf-turnstile') ||
                          !!document.getElementById('challenge-running');
                      if (hasCf) {
                        send({ type: 'status', msg: '检测到安全真人验证，请点击勾选验证框，验证后将自动接管下载' });
                        return;
                      }
                      if (!window.__stardewNwPopupFetchHooked) {
                        window.__stardewNwPopupFetchHooked = true;
                        const origFetch = window.fetch;
                        window.fetch = async function(...args) {
                          const resp = await origFetch.apply(this, args);
                          try {
                            const reqUrl = String(args[0] || '');
                            if (reqUrl.includes('GenerateDownloadUrl')) {
                              const txt = await resp.clone().text();
                              const j = JSON.parse(txt);
                              if (j && j.url && j.url.startsWith('http')) {
                                send({
                                  type: 'download_url',
                                  url: j.url,
                                  cookie: document.cookie || '',
                                  ua: navigator.userAgent || ''
                                });
                              }
                            }
                          } catch (_) {}
                          return resp;
                        };
                      }
                      // 无真人验证时补探一次直链（解决网速慢刚巧超时的场景），失败则自动定位 Slow Download
                      const fid = $fid;
                      if (fid > 0 && !window.__stardewNwPopupProbed) {
                        window.__stardewNwPopupProbed = true;
                        fetch('/Core/Libs/Common/Managers/Downloads?GenerateDownloadUrl', {
                          method: 'POST',
                          credentials: 'include',
                          headers: {
                            'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
                            'X-Requested-With': 'XMLHttpRequest'
                          },
                          body: 'fid=' + fid + '&game_id=1303'
                        }).then(r => r.text()).then(txt => {
                          try {
                            const j = JSON.parse(txt);
                            if (j && j.url && j.url.startsWith('http')) {
                              send({
                                type: 'download_url',
                                url: j.url,
                                cookie: document.cookie || '',
                                ua: navigator.userAgent || ''
                              });
                              return;
                            }
                          } catch (_) {}
                          send({ type: 'status', msg: '请等待按钮加载后点击下方 Slow Download，将自动接管进下载管理' });
                        }).catch(() => {});
                      }
                      var tries = 0;
                      var timer = setInterval(function() {
                        tries++;
                        var comp = document.querySelector('mod-file-download');
                        if (comp) {
                          comp.scrollIntoView({behavior: 'smooth', block: 'start'});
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
                      }, 350);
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
                // 登录成功后重置后台静默会话，确保立刻使用最新 Cookie
                NexusWebViewPage.resetSilentSession();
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
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (isLogin)
            TextButton(
              onPressed: () {
                NexusWebViewPage.resetSilentSession();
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
          if (_statusTip != null && _statusTip!.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _statusTip!,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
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
