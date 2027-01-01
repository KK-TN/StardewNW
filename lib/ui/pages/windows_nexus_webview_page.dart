import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_windows/webview_windows.dart';
import '../../main.dart';
import '../../models/mod_models.dart';
import '../../services/app_log_service.dart';
import 'nexus_webview_page.dart';

/// Windows 桌面端内置 Edge WebView2 网页容器
/// 解决桌面端跳外部浏览器登录返不回来的问题：
/// 1. 使用持久化 AppData/webview2_data 目录，重启不丢登录 Cookie；
/// 2. 登录完成后自动识别账号名与会员身份并关闭返回；
/// 3. 免费下载模式支持直接拦截下载直链并交给应用内下载管理队列。
class WindowsNexusWebViewPage extends StatefulWidget {
  const WindowsNexusWebViewPage({
    super.key,
    required this.mode,
    required this.initialUrl,
    required this.title,
    this.fileId,
  });

  final NexusWebViewMode mode;
  final String initialUrl;
  final String title;
  final int? fileId;

  static bool _envInitialized = false;

  /// 全局一次性初始化持久化 WebView2 环境目录
  static Future<void> ensureEnvironmentInitialized() async {
    if (!Platform.isWindows || _envInitialized) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final dataDir = Directory(p.join(supportDir.path, 'webview2_data'));
      if (!await dataDir.exists()) {
        await dataDir.create(recursive: true);
      }
      await WebviewController.initializeEnvironment(
        userDataPath: dataDir.path,
      );
      _envInitialized = true;
    } catch (e) {
      // 如果已被初始化过则忽略异常
      _envInitialized = true;
      AppLogService.instance.warn('WebView2', '初始化环境提示：$e');
    }
  }

  static const String _lightweightOriginUrl =
      'https://www.nexusmods.com/stardewvalley/about';
  static WebviewController? _silentCtrl;
  static OverlayEntry? _silentEntry;
  static final List<StreamSubscription<dynamic>> _silentSubs = [];
  static bool _silentOriginReady = false;
  static Timer? _silentIdleTimer;
  static int _silentReqSeq = 0;
  static Completer<NexusWebViewResult>? _silentCompleter;
  static Completer<ModEndorseResult>? _silentEndorseCompleter;
  static bool _silentEndorseTarget = true;
  static int? _silentReqId;
  static Future<void> Function(WebviewController ctrl)? _silentDispatcher;
  static String _silentLatestUrl = '';
  static bool _silentProbeDispatched = false;
  static Future<void> _silentLock = Future.value();

  /// 清理 Windows 后台复用的同源隐藏 WebView2 会话（退出登录/切换账号/异常时重置）
  static void resetSilentSession() {
    _silentIdleTimer?.cancel();
    _silentIdleTimer = null;
    _silentOriginReady = false;
    _silentProbeDispatched = false;
    _silentReqId = null;
    _silentDispatcher = null;
    _silentLatestUrl = '';
    for (final s in _silentSubs) {
      s.cancel();
    }
    _silentSubs.clear();
    try {
      _silentEntry?.remove();
    } catch (_) {}
    _silentEntry = null;
    final oldCtrl = _silentCtrl;
    _silentCtrl = null;
    if (oldCtrl != null && oldCtrl.value.isInitialized) {
      unawaited(oldCtrl.dispose().catchError((_) {}));
    }
  }

  static void _bumpSilentIdleTimer() {
    _silentIdleTimer?.cancel();
    _silentIdleTimer = Timer(const Duration(minutes: 5), resetSilentSession);
  }

  static void _completeSilentPending(NexusWebViewResult res) {
    final c = _silentCompleter;
    _silentCompleter = null;
    _silentReqId = null;
    _silentDispatcher = null;
    if (c != null && !c.isCompleted) {
      c.complete(res);
    }
  }

  static void _completeSilentEndorse(ModEndorseResult res) {
    final c = _silentEndorseCompleter;
    _silentEndorseCompleter = null;
    _silentReqId = null;
    _silentDispatcher = null;
    if (c != null && !c.isCompleted) {
      c.complete(res);
    }
  }

  static bool get _hasSilentActivePending =>
      (_silentCompleter != null && !_silentCompleter!.isCompleted) ||
      (_silentEndorseCompleter != null &&
          !_silentEndorseCompleter!.isCompleted);

  /// Windows 端无弹窗后台静默取直链（与 Android 端完全对称）：
  /// 通过根 Overlay 复用 1x1 隐藏 Edge WebView2（共享持久化登录 Cookie 与同 TLS 指纹），
  /// 首次热身极轻量同源页后保活 5 分钟，连续下载 0.5 秒出直链；
  /// 仅在未登录或遇 CF 真人验证时返回精准原因，交由弹窗让用户本人操作。
  static Future<NexusWebViewResult> trySilentFetchDownloadUrl({
    required BuildContext context,
    required int modId,
    required int fileId,
    Duration timeout = const Duration(seconds: 16),
  }) async {
    if (!Platform.isWindows) {
      return const NexusWebViewResult(failureReason: 'unsupported');
    }
    final fallbackOverlay = Overlay.maybeOf(context);
    final resultCompleter = Completer<NexusWebViewResult>();
    _silentLock = _silentLock.catchError((_) {}).then((_) async {
      try {
        final res = await _runSingleSilentFetch(
          fallbackOverlay: fallbackOverlay,
          fileId: fileId,
          coldTimeout: timeout,
          warmTimeout: const Duration(seconds: 9),
        );
        resultCompleter.complete(res);
      } catch (e) {
        resultCompleter.complete(
          NexusWebViewResult(failureReason: 'win_silent_err:$e'),
        );
      }
    });
    return resultCompleter.future;
  }

  /// Windows 端无弹窗直接同步点赞 / 取消赞至原 N 网作者 MOD（复用持久化 Edge WebView2 同源会话）
  static Future<ModEndorseResult> trySilentEndorseMod({
    required BuildContext context,
    required int modId,
    required String modUid,
    required bool endorse,
    Duration timeout = const Duration(seconds: 16),
  }) async {
    if (!Platform.isWindows) {
      return ModEndorseResult.fromRawError(
        'unsupported',
        targetEndorse: endorse,
      );
    }
    final fallbackOverlay = Overlay.maybeOf(context);
    final resultCompleter = Completer<ModEndorseResult>();
    _silentLock = _silentLock.catchError((_) {}).then((_) async {
      try {
        final res = await _runSingleSilentEndorse(
          fallbackOverlay: fallbackOverlay,
          modId: modId,
          modUid: modUid,
          endorse: endorse,
          coldTimeout: timeout,
          warmTimeout: const Duration(seconds: 10),
        );
        resultCompleter.complete(res);
      } catch (e) {
        resultCompleter.complete(
          ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse),
        );
      }
    });
    return resultCompleter.future;
  }

  /// 统一挂载 Windows 1x1 隐藏同源 WebView2 会话（供下载与点赞共用）
  static Future<void> _mountSilentColdSession(OverlayState overlay) async {
    _silentProbeDispatched = false;
    final ctrl = WebviewController();
    await ctrl.initialize();
    await ctrl.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);

    _silentSubs.add(
      ctrl.url.listen((url) {
        _silentLatestUrl = url;
        if (_silentCompleter != null &&
            !_silentCompleter!.isCompleted &&
            NexusWebViewPage.isNexusDownloadUrl(url)) {
          _completeSilentPending(
            NexusWebViewResult(interceptedDownloadUrl: url),
          );
        }
      }),
    );

    _silentSubs.add(
      ctrl.webMessage.listen((raw) {
        if (!_hasSilentActivePending) return;
        try {
          final map = raw is String ? jsonDecode(raw) : raw;
          if (map is Map) {
            final respReqId = int.tryParse((map['reqId'] ?? '').toString());
            if (respReqId != null &&
                _silentReqId != null &&
                respReqId != _silentReqId) {
              return;
            }

            // 1. 优先处理「同步点赞」回调
            if (_silentEndorseCompleter != null &&
                !_silentEndorseCompleter!.isCompleted) {
              final target = _silentEndorseTarget;
              if (map['endorseOk'] == true) {
                _silentOriginReady = true;
                _bumpSilentIdleTimer();
                _completeSilentEndorse(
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
              final err = (map['error'] ?? 'unknown').toString();
              AppLogService.instance.warn(
                'SilentEndorse',
                'Windows 同步点赞未成功（reason=$err, target=$target）',
              );
              if (err == 'cf_challenge' ||
                  err == 'not_logged_in' ||
                  err == 'http_401' ||
                  err == 'http_403') {
                resetSilentSession();
              } else {
                _silentOriginReady = true;
                _bumpSilentIdleTimer();
              }
              _completeSilentEndorse(
                ModEndorseResult.fromRawError(err, targetEndorse: target),
              );
              return;
            }

            // 2. 处理「静默取下载直链」回调
            final url = (map['url'] ?? '').toString();
            if (url.startsWith('http')) {
              _silentOriginReady = true;
              _bumpSilentIdleTimer();
              _completeSilentPending(
                NexusWebViewResult(
                  interceptedDownloadUrl: url,
                  cookieHeader: (map['cookie'] ?? '').toString(),
                  userAgent: (map['ua'] ?? '').toString(),
                ),
              );
              return;
            }
            final err = (map['error'] ?? 'unknown').toString();
            AppLogService.instance.warn(
              'SilentDownload',
              'Windows 静默取直链未命中（reason=$err）',
            );
            if (err == 'cf_challenge' ||
                err == 'not_logged_in' ||
                err == 'http_401' ||
                err == 'http_403') {
              resetSilentSession();
            } else {
              _silentOriginReady = true;
              _bumpSilentIdleTimer();
            }
            _completeSilentPending(NexusWebViewResult(failureReason: err));
            return;
          }
        } catch (_) {}
        if (_silentEndorseCompleter != null &&
            !_silentEndorseCompleter!.isCompleted) {
          _completeSilentEndorse(
            ModEndorseResult.fromRawError(
              'parse_error',
              targetEndorse: _silentEndorseTarget,
            ),
          );
        } else {
          _completeSilentPending(
            const NexusWebViewResult(failureReason: 'parse_error'),
          );
        }
      }),
    );

    _silentSubs.add(
      ctrl.loadingState.listen((state) async {
        if (!_hasSilentActivePending ||
            state != LoadingState.navigationCompleted) {
          return;
        }
        final lower = _silentLatestUrl.toLowerCase();
        if (lower.contains('/auth/sign_in') || lower.contains('/login')) {
          resetSilentSession();
          if (_silentEndorseCompleter != null &&
              !_silentEndorseCompleter!.isCompleted) {
            _completeSilentEndorse(
              ModEndorseResult.fromRawError(
                'not_logged_in',
                targetEndorse: _silentEndorseTarget,
              ),
            );
          } else {
            _completeSilentPending(
              const NexusWebViewResult(failureReason: 'not_logged_in'),
            );
          }
          return;
        }
        if (!lower.contains('nexusmods.com') ||
            _silentProbeDispatched ||
            _silentDispatcher == null) {
          return;
        }
        _silentProbeDispatched = true;
        await _silentDispatcher!(ctrl);
      }),
    );

    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -10,
        top: -10,
        width: 1,
        height: 1,
        child: IgnorePointer(
          child: Opacity(
            opacity: 0.01,
            child: Webview(ctrl, width: 1, height: 1),
          ),
        ),
      ),
    );
    _silentCtrl = ctrl;
    _silentEntry = entry;
    overlay.insert(entry);
    await ctrl.loadUrl(_lightweightOriginUrl);
  }

  static Future<NexusWebViewResult> _runSingleSilentFetch({
    required OverlayState? fallbackOverlay,
    required int fileId,
    required Duration coldTimeout,
    required Duration warmTimeout,
  }) async {
    final overlay = rootNavigatorKey.currentState?.overlay ?? fallbackOverlay;
    if (overlay == null) {
      return const NexusWebViewResult(failureReason: 'no_overlay');
    }

    try {
      final version = await WebviewController.getWebViewVersion();
      if (version == null || version.isEmpty) {
        return const NexusWebViewResult(failureReason: 'no_webview2');
      }
      await ensureEnvironmentInitialized();
    } catch (e) {
      return NexusWebViewResult(failureReason: 'init_error:$e');
    }

    final reqId = ++_silentReqSeq;
    final completer = Completer<NexusWebViewResult>();
    Future<void> dispatcher(WebviewController c) =>
        _executeSilentFetchJs(c, reqId: reqId, fileId: fileId);

    final isWarm =
        _silentCtrl != null && _silentEntry != null && _silentOriginReady;
    final effectiveTimeout = isWarm ? warmTimeout : coldTimeout;

    final timer = Timer(effectiveTimeout, () {
      AppLogService.instance.warn(
        'SilentDownload',
        'Windows 静默取直链超时（warm=$isWarm, ${effectiveTimeout.inSeconds}s, fileId=$fileId）',
      );
      resetSilentSession();
      _completeSilentPending(
        const NexusWebViewResult(failureReason: 'timeout'),
      );
    });

    try {
      if (isWarm) {
        _silentCompleter = completer;
        _silentReqId = reqId;
        _silentDispatcher = dispatcher;
        _bumpSilentIdleTimer();
        await dispatcher(_silentCtrl!);
      } else {
        resetSilentSession();
        _silentCompleter = completer;
        _silentReqId = reqId;
        _silentDispatcher = dispatcher;
        await _mountSilentColdSession(overlay);
      }

      final result = await completer.future;
      if (isWarm && result.interceptedDownloadUrl == null) {
        final r = result.failureReason ?? '';
        if (r == 'timeout' ||
            r == 'cf_challenge' ||
            r == 'not_logged_in' ||
            r == 'http_401' ||
            r == 'http_403' ||
            r.startsWith('script_err')) {
          resetSilentSession();
        }
      }
      return result;
    } catch (e) {
      resetSilentSession();
      _completeSilentPending(NexusWebViewResult(failureReason: 'load_err:$e'));
      return NexusWebViewResult(failureReason: 'load_err:$e');
    } finally {
      timer.cancel();
    }
  }

  static Future<ModEndorseResult> _runSingleSilentEndorse({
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

    try {
      final version = await WebviewController.getWebViewVersion();
      if (version == null || version.isEmpty) {
        return ModEndorseResult.fromRawError(
          '当前系统缺少 Edge WebView2 运行时，请先安装或改用 API Key。',
          targetEndorse: endorse,
        );
      }
      await ensureEnvironmentInitialized();
    } catch (e) {
      return ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse);
    }

    final reqId = ++_silentReqSeq;
    final completer = Completer<ModEndorseResult>();
    Future<void> dispatcher(WebviewController c) => _executeSilentEndorseJs(
          c,
          reqId: reqId,
          modId: modId,
          modUid: modUid,
          endorse: endorse,
        );

    final isWarm =
        _silentCtrl != null && _silentEntry != null && _silentOriginReady;
    final effectiveTimeout = isWarm ? warmTimeout : coldTimeout;

    final timer = Timer(effectiveTimeout, () {
      AppLogService.instance.warn(
        'SilentEndorse',
        'Windows 同步点赞超时（warm=$isWarm, ${effectiveTimeout.inSeconds}s, modId=$modId）',
      );
      resetSilentSession();
      _completeSilentEndorse(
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
        _silentEndorseCompleter = completer;
        _silentEndorseTarget = endorse;
        _silentReqId = reqId;
        _silentDispatcher = dispatcher;
        _bumpSilentIdleTimer();
        await dispatcher(_silentCtrl!);
      } else {
        resetSilentSession();
        _silentEndorseCompleter = completer;
        _silentEndorseTarget = endorse;
        _silentReqId = reqId;
        _silentDispatcher = dispatcher;
        await _mountSilentColdSession(overlay);
      }

      final result = await completer.future;
      if (isWarm && !result.success) {
        final code = result.errorCode ?? '';
        if (code == 'timeout' ||
            code == 'cf_challenge' ||
            code == 'not_logged_in') {
          resetSilentSession();
        }
      }
      return result;
    } catch (e) {
      resetSilentSession();
      final errRes =
          ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse);
      _completeSilentEndorse(errRes);
      return errRes;
    } finally {
      timer.cancel();
    }
  }

  static Future<void> _executeSilentEndorseJs(
    WebviewController ctrl, {
    required int reqId,
    required int modId,
    required String modUid,
    required bool endorse,
  }) async {
    try {
      final js = NexusWebViewPage.buildEndorseJsScript(
        reqId: reqId,
        modId: modId,
        modUid: modUid,
        endorse: endorse,
        allowDefer: false,
        postMessageExpr:
            'if (window.chrome && window.chrome.webview) { window.chrome.webview.postMessage(JSON.stringify(obj)); }',
      );
      await ctrl.executeScript(js);
    } catch (e) {
      _completeSilentEndorse(
        ModEndorseResult.fromRawError(e.toString(), targetEndorse: endorse),
      );
    }
  }

  static Future<void> _executeSilentFetchJs(
    WebviewController ctrl, {
    required int reqId,
    required int fileId,
  }) async {
    try {
      await ctrl.executeScript('''
        (async function() {
          const reqId = $reqId;
          function send(obj) {
            try {
              obj.reqId = reqId;
              if (window.chrome && window.chrome.webview) {
                window.chrome.webview.postMessage(JSON.stringify(obj));
              }
            } catch (_) {}
          }
          try {
            const title = (document.title || '').toLowerCase();
            if (title.includes('just a moment') ||
                document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
                document.querySelector('.cf-turnstile') ||
                document.getElementById('challenge-running')) {
              send({ error: 'cf_challenge' });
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
                send({ error: 'not_logged_in' });
              } else if (resp.status === 403) {
                const l = rawText.toLowerCase();
                send({ error: (l.includes('cloudflare') || l.includes('just a moment')) ? 'cf_challenge' : 'http_403' });
              } else {
                send({ error: 'http_' + resp.status });
              }
              return;
            }
            let json = null;
            try { json = JSON.parse(rawText); } catch (_) {}
            if (json && json.url && json.url.startsWith('http')) {
              send({
                url: json.url,
                cookie: document.cookie || '',
                ua: navigator.userAgent || ''
              });
              return;
            }
            const lowerTxt = rawText.toLowerCase();
            if (lowerTxt.includes('log in') || lowerTxt.includes('sign in') || lowerTxt.includes('logged in')) {
              send({ error: 'not_logged_in' });
            } else if (lowerTxt.includes('cloudflare') || lowerTxt.includes('just a moment')) {
              send({ error: 'cf_challenge' });
            } else {
              send({ error: 'need_manual' });
            }
          } catch (e) {
            send({ error: String(e) });
          }
        })();
      ''');
    } catch (e) {
      _completeSilentPending(NexusWebViewResult(failureReason: 'script_err:$e'));
    }
  }

  @override
  State<WindowsNexusWebViewPage> createState() =>
      _WindowsNexusWebViewPageState();
}

class _WindowsNexusWebViewPageState extends State<WindowsNexusWebViewPage> {
  final WebviewController _controller = WebviewController();
  final List<StreamSubscription<dynamic>> _subs = [];

  bool _initializing = true;
  bool _loading = true;
  bool _returned = false;
  String? _initError;
  String _currentUrl = '';
  String _statusTip = '正在加载 Nexus Mods 页面...';

  @override
  void initState() {
    super.initState();
    _initWebView();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    if (_controller.value.isInitialized) {
      _controller.dispose();
    }
    super.dispose();
  }

  Future<void> _initWebView() async {
    try {
      final version = await WebviewController.getWebViewVersion();
      if (version == null || version.isEmpty) {
        if (!mounted) return;
        setState(() {
          _initializing = false;
          _initError =
              '当前 Windows 系统尚未安装 Microsoft Edge WebView2 运行时，无法打开内置网页。';
        });
        return;
      }

      await WindowsNexusWebViewPage.ensureEnvironmentInitialized();
      await _controller.initialize();
      await _controller.setPopupWindowPolicy(
        WebviewPopupWindowPolicy.sameWindow,
      );

      _subs.add(
        _controller.url.listen((url) {
          if (!mounted) return;
          _currentUrl = url;
          setState(() {});
          _onUrlChanged(url);
        }),
      );

      _subs.add(
        _controller.loadingState.listen((state) {
          if (!mounted) return;
          setState(() => _loading = state == LoadingState.loading);
          if (state == LoadingState.navigationCompleted) {
            _onNavigationCompleted();
          }
        }),
      );

      _subs.add(
        _controller.webMessage.listen((msg) {
          _handleWebMessage(msg);
        }),
      );

      await _controller.loadUrl(widget.initialUrl);
      if (mounted) {
        setState(() {
          _initializing = false;
          _statusTip = widget.mode == NexusWebViewMode.login
              ? '请直接在此窗口输入 N 网邮箱/用户名与密码登录，登完会自动返回'
              : '正在自动获取下载直链；如出现真人验证，请点击验证即可开始下载';
        });
      }
    } catch (e) {
      AppLogService.instance.error('WebView2', 'Windows 内置网页初始化失败：$e');
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _initError = '内置网页启动失败：$e';
      });
    }
  }

  void _onUrlChanged(String url) {
    if (_returned) return;
    if (widget.mode == NexusWebViewMode.downloadIntercept &&
        NexusWebViewPage.isNexusDownloadUrl(url)) {
      _finishWithDownload(url: url);
    }
  }

  Future<void> _onNavigationCompleted() async {
    if (_returned || !_controller.value.isInitialized) return;
    final lower = _currentUrl.toLowerCase();

    if (widget.mode == NexusWebViewMode.login) {
      // 离开登录表单页后，自动检查账号登录状态与用户名
      final onLoginForm =
          lower.contains('/auth/sign_in') || lower.contains('/login');
      if (!onLoginForm && lower.contains('nexusmods.com')) {
        await Future.delayed(const Duration(milliseconds: 700));
        if (!mounted || _returned) return;
        await _probeLoginState(autoReturn: true);
      }
      return;
    }

    // 下载接管模式：自动检测是否遇到 CF 验证，未遇到则直接同源申请下载直链并定位按钮
    if (widget.mode == NexusWebViewMode.downloadIntercept &&
        lower.contains('nexusmods.com')) {
      await _tryFetchOrHookDownload();
    }
  }

  /// 通过页面内同源脚本检测 N 网登录状态与真实用户名
  Future<void> _probeLoginState({required bool autoReturn}) async {
    if (_returned || !_controller.value.isInitialized) return;
    try {
      final res = await _controller.executeScript(r'''
        (function() {
          try {
            const url = location.href.toLowerCase();
            if (url.includes('/auth/sign_in') || url.includes('/login')) {
              return { loggedIn: false };
            }
            const html = document.documentElement ? document.documentElement.innerHTML : '';
            const selectors = [
              'a[href*="/users/myaccount"]',
              'a[href*="/profile/"]',
              '[data-testid="user-menu"]',
              'button[aria-label*="profile" i]',
              'img[alt*="avatar" i]',
              '#user-profile-menu'
            ];
            let foundNode = null;
            for (const sel of selectors) {
              const el = document.querySelector(sel);
              if (el) { foundNode = el; break; }
            }
            const hasSession = document.cookie.includes('nexusmods_session') ||
              document.cookie.includes('sid_develop') ||
              html.includes('users/myaccount') ||
              html.includes('sign_out') ||
              !!foundNode;
            if (!hasSession) {
              return { loggedIn: false };
            }
            let username = '';
            const profileLinks = document.querySelectorAll('a[href*="/profile/"]');
            for (const a of profileLinks) {
              const m = (a.getAttribute('href') || '').match(/\/profile\/([^\/?#]+)/i);
              if (m && m[1] && m[1].toLowerCase() !== 'edit') {
                username = decodeURIComponent(m[1]);
                break;
              }
            }
            if (!username) {
              const titleEl = document.querySelector('.user-profile-menu .username, [data-testid="username"]');
              if (titleEl) username = (titleEl.textContent || '').trim();
            }
            return {
              loggedIn: true,
              username: username,
              cookie: document.cookie || '',
              ua: navigator.userAgent || ''
            };
          } catch (e) {
            return { loggedIn: false, error: String(e) };
          }
        })();
      ''');

      if (res is Map && res['loggedIn'] == true) {
        WindowsNexusWebViewPage.resetSilentSession();
        final uname = (res['username'] ?? '').toString().trim();
        _finish(
          NexusWebViewResult(
            loggedIn: true,
            username: uname.isNotEmpty ? uname : null,
            cookieHeader: (res['cookie'] ?? '').toString(),
            userAgent: (res['ua'] ?? '').toString(),
          ),
        );
      } else if (!autoReturn && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('尚未检测到 N 网登录状态，请先完成登录再点击同步。')),
        );
      }
    } catch (e) {
      AppLogService.instance.warn('WebView2', '检测登录态异常：$e');
    }
  }

  /// 在下载页尝试同源直接取下载直链，同时监听页面上的慢速下载按钮点击
  Future<void> _tryFetchOrHookDownload() async {
    final fid = widget.fileId;
    if (fid == null || fid <= 0) return;

    await _controller.executeScript('''
      (function() {
        if (window.__stardewNwHooked) return;
        window.__stardewNwHooked = true;

        function post(obj) {
          try {
            if (window.chrome && window.chrome.webview) {
              window.chrome.webview.postMessage(JSON.stringify(obj));
            }
          } catch (_) {}
        }

        // 1. 先检查是否遇到 Cloudflare 真人验证
        const title = (document.title || '').toLowerCase();
        const hasCf = title.includes('just a moment') ||
          !!document.querySelector('iframe[src*="challenges.cloudflare.com"]') ||
          !!document.getElementById('challenge-running');
        if (hasCf) {
          post({ type: 'status', msg: '检测到安全真人验证，请点击勾选验证框，完成后将自动接管下载' });
          return;
        }

        // 2. 尝试直接同源申请下载直链（已登录且无验证时直接秒下）
        fetch('/Core/Libs/Common/Managers/Downloads?GenerateDownloadUrl', {
          method: 'POST',
          credentials: 'include',
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
            'X-Requested-With': 'XMLHttpRequest'
          },
          body: 'fid=$fid&game_id=1303'
        }).then(r => r.text()).then(txt => {
          try {
            const j = JSON.parse(txt);
            if (j && j.url && j.url.startsWith('http')) {
              post({
                type: 'download_url',
                url: j.url,
                cookie: document.cookie || '',
                ua: navigator.userAgent || ''
              });
              return;
            }
          } catch (_) {}
          // 若需页面手动点 Slow Download，则自动滚动定位到下载组件
          const dlComp = document.querySelector('mod-file-download, #slowDownloadButton, .mod-file-download');
          if (dlComp) {
            dlComp.scrollIntoView({ behavior: 'smooth', block: 'center' });
          }
          post({ type: 'status', msg: '请点击下方「Slow Download」按钮，系统将自动接管进下载管理' });
        }).catch(() => {});

        // 3. 拦截页面点击 Slow Download 后异步返回的直链
        const origFetch = window.fetch;
        window.fetch = async function(...args) {
          const resp = await origFetch.apply(this, args);
          try {
            const reqUrl = String(args[0] || '');
            if (reqUrl.includes('GenerateDownloadUrl')) {
              const cloned = resp.clone();
              const txt = await cloned.text();
              const j = JSON.parse(txt);
              if (j && j.url && j.url.startsWith('http')) {
                post({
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
      })();
    ''');
  }

  void _handleWebMessage(dynamic raw) {
    if (_returned) return;
    try {
      final map = raw is String ? jsonDecode(raw) : raw;
      if (map is! Map) return;
      final type = map['type']?.toString();
      if (type == 'download_url') {
        final url = (map['url'] ?? '').toString();
        if (url.startsWith('http')) {
          _finishWithDownload(
            url: url,
            cookie: (map['cookie'] ?? '').toString(),
            ua: (map['ua'] ?? '').toString(),
          );
        }
      } else if (type == 'status' && mounted) {
        setState(() => _statusTip = (map['msg'] ?? _statusTip).toString());
      }
    } catch (_) {}
  }

  Future<void> _finishWithDownload({
    required String url,
    String? cookie,
    String? ua,
  }) async {
    String finalCookie = cookie ?? '';
    String finalUa = ua ?? '';
    if (finalCookie.isEmpty && _controller.value.isInitialized) {
      try {
        final res = await _controller.executeScript(
          '({ cookie: document.cookie || "", ua: navigator.userAgent || "" })',
        );
        if (res is Map) {
          finalCookie = (res['cookie'] ?? '').toString();
          finalUa = (res['ua'] ?? '').toString();
        }
      } catch (_) {}
    }
    _finish(
      NexusWebViewResult(
        interceptedDownloadUrl: url,
        cookieHeader: finalCookie.isNotEmpty ? finalCookie : null,
        userAgent: finalUa.isNotEmpty ? finalUa : null,
      ),
    );
  }

  void _finish(NexusWebViewResult result) {
    if (_returned) return;
    _returned = true;
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.mode == NexusWebViewMode.login)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FilledButton.tonalIcon(
                onPressed: () => _probeLoginState(autoReturn: false),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                label: const Text('已登录，立即同步'),
              ),
            ),
          IconButton(
            tooltip: '刷新页面',
            icon: const Icon(Icons.refresh_rounded, size: 19),
            onPressed: _controller.value.isInitialized
                ? () => _controller.reload()
                : null,
          ),
          IconButton(
            tooltip: '使用系统浏览器打开',
            icon: const Icon(Icons.open_in_new_rounded, size: 19),
            onPressed: () => launchUrl(
              Uri.parse(_currentUrl.isNotEmpty ? _currentUrl : widget.initialUrl),
              mode: LaunchMode.externalApplication,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 15,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _statusTip,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                if (_loading)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _initializing
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('正在启动内置 Edge WebView2 登录组件...'),
                      ],
                    ),
                  )
                : _initError != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.web_asset_off_rounded,
                                size: 48,
                                color: Colors.orange,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _initError!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(height: 1.5),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                children: [
                                  FilledButton.icon(
                                    onPressed: () => launchUrl(
                                      Uri.parse(
                                        'https://developer.microsoft.com/zh-cn/microsoft-edge/webview2/',
                                      ),
                                      mode: LaunchMode.externalApplication,
                                    ),
                                    icon: const Icon(Icons.download_rounded,
                                        size: 16),
                                    label: const Text('安装 WebView2 运行时'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () => launchUrl(
                                      Uri.parse(widget.initialUrl),
                                      mode: LaunchMode.externalApplication,
                                    ),
                                    icon: const Icon(Icons.open_in_new_rounded,
                                        size: 16),
                                    label: const Text('改用外部浏览器打开'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : Webview(_controller),
          ),
        ],
      ),
    );
  }
}
