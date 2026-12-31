import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/mod_models.dart';
import '../../services/account_sync_service.dart';
import '../../services/app_update_service.dart';
import '../../services/download_manager_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import 'account_sync_page.dart';
import 'app_settings_page.dart';
import 'download_manager_page.dart';
import 'favorites_page.dart';
import 'feedback_page.dart';
import 'history_page.dart';
import 'mod_detail_page.dart';
import 'nexus_webview_page.dart';
import 'sponsor_page.dart';
import 'windows_nexus_webview_page.dart';

/// 极简清爽版「我的」页面：账号分仓卡片、收藏/下载/历史/云同步、设置、支持作者与反馈
class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.downloadManager,
    required this.accountSyncService,
    required this.updateService,
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final DownloadManagerService downloadManager;
  final AccountSyncService accountSyncService;
  final AppUpdateService updateService;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  void _openFavoritesPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FavoritesPage(
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
        ),
      ),
    );
  }

  void _openDownloadManager() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DownloadManagerPage(
          downloadManager: widget.downloadManager,
          settingsService: widget.settingsService,
          installerService: widget.installerService,
          onOpenModDetail: (modId) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ModDetailPage(
                  modId: modId,
                  settingsService: widget.settingsService,
                  apiService: widget.apiService,
                  compatService: widget.compatService,
                  translationService: widget.translationService,
                  installerService: widget.installerService,
                  downloadManager: widget.downloadManager,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openAccountSyncPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AccountSyncPage(
          settingsService: widget.settingsService,
          syncService: widget.accountSyncService,
        ),
      ),
    );
  }

  void _openHistoryPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HistoryPage(
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
        ),
      ),
    );
  }

  void _openSettingsPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AppSettingsPage(
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          updateService: widget.updateService,
        ),
      ),
    );
  }

  void _openSponsorPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const SponsorPage(),
      ),
    );
  }

  void _openFeedbackPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FeedbackPage(
          settingsService: widget.settingsService,
          dio: widget.apiService.dio,
        ),
      ),
    );
  }

  Future<void> _showLoginSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '登录 Nexus Mods 账号',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              '直接使用你的 N 网用户名/邮箱与密码登录，登录状态将自动记住。',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Card(
              child: ListTile(
                dense: true,
                leading: const CircleAvatar(
                  radius: 18,
                  child: Icon(Icons.mail_outline_rounded, size: 18),
                ),
                title: const Text(
                  '邮箱 / 用户名 + 密码登录（推荐）',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text('直接打开 N 网官方登录页，登完自动返回'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(ctx);
                  if (NexusWebViewPage.isSupportedPlatform ||
                      Platform.isWindows) {
                    _loginViaBuiltInWebView();
                  } else {
                    launchUrl(
                      Uri.parse('https://users.nexusmods.com/auth/sign_in'),
                      mode: LaunchMode.externalApplication,
                    );
                  }
                },
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                dense: true,
                leading: const CircleAvatar(
                  radius: 18,
                  child: Icon(Icons.workspace_premium_outlined, size: 18),
                ),
                title: const Text(
                  'Premium 会员极速直连授权（可选）',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('仅付费会员需要：绑定 API Key 启用极速直链'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(ctx);
                  _showApiKeyLoginDialog();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _loginViaBuiltInWebView() async {
    final messenger = ScaffoldMessenger.of(context);
    final res = await Navigator.of(context).push<NexusWebViewResult>(
      MaterialPageRoute(
        builder: (_) => Platform.isWindows
            ? const WindowsNexusWebViewPage(
                mode: NexusWebViewMode.login,
                initialUrl: 'https://users.nexusmods.com/auth/sign_in',
                title: '登录 Nexus Mods',
              )
            : const NexusWebViewPage(
                mode: NexusWebViewMode.login,
                initialUrl: 'https://users.nexusmods.com/auth/sign_in',
                title: '登录 Nexus Mods',
              ),
      ),
    );

    if (res?.loggedIn == true) {
      final old = widget.settingsService.userProfile;
      final detectedName = (res?.username ?? '').trim();
      final updated = NexusUserProfile(
        isLoggedIn: true,
        isWebLoggedIn: true,
        userId: old.userId,
        username: detectedName.isNotEmpty
            ? detectedName
            : (old.username.isNotEmpty ? old.username : 'N网已登录用户'),
        avatarUrl: old.avatarUrl,
        isPremium: old.isPremium,
      );
      await widget.settingsService.updateUserProfile(updated);
      messenger.showSnackBar(
        SnackBar(content: Text('登录成功（${updated.username}）！')),
      );
    }
  }

  Future<void> _showApiKeyLoginDialog() async {
    final ctrl = TextEditingController(
      text: widget.settingsService.settings.nexusApiKey,
    );
    bool verifying = false;
    String? errText;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('API Key 登录与身份识别'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('填入个人 API Key，自动验证用户名与会员身份。'),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                decoration: InputDecoration(
                  labelText: 'Personal API Key',
                  errorText: errText,
                ),
              ),
              const SizedBox(height: 6),
              TextButton.icon(
                onPressed: () => launchUrl(
                  Uri.parse('https://next.nexusmods.com/settings/api-keys'),
                  mode: LaunchMode.externalApplication,
                ),
                icon: const Icon(Icons.open_in_new, size: 15),
                label: const Text('去 N 网复制我的 API Key'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: verifying ? null : () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: verifying
                  ? null
                  : () async {
                      setDialogState(() {
                        verifying = true;
                        errText = null;
                      });
                      try {
                        final profile = await widget.apiService
                            .validateApiKey(ctrl.text.trim());
                        await widget.settingsService.updateUserProfile(
                          profile,
                          apiKey: ctrl.text.trim(),
                        );
                        widget.apiService
                            .applySettings(widget.settingsService.settings);
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx);
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '欢迎回来，${profile.username}（${profile.membershipLabel}）',
                            ),
                          ),
                        );
                      } catch (e) {
                        setDialogState(() {
                          verifying = false;
                          errText = e.toString();
                        });
                      }
                    },
              child: verifying
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('验证并登录'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.settingsService,
        widget.downloadManager,
        widget.accountSyncService,
        widget.updateService,
      ]),
      builder: (context, _) {
        final user = widget.settingsService.userProfile;
        final isSignedIn = user.isLoggedIn || user.isWebLoggedIn;
        final activeCount = widget.downloadManager.downloadingCount;
        final completedCount = widget.settingsService.downloads.length;
        final webDav = widget.settingsService.webDavConfig;
        final hasUpdate = widget.updateService.hasAvailableUpdate;
        final latestVer = widget.updateService.latestRelease?.latestVersion ?? '';
        final theme = Theme.of(context);

        return Scaffold(
          appBar: AppBar(title: const Text('我的')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
                children: [
                  // 1. 顶部账号卡片
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 21,
                            backgroundColor:
                                theme.colorScheme.primaryContainer,
                            backgroundImage: user.avatarUrl.isNotEmpty
                                ? CachedNetworkImageProvider(user.avatarUrl)
                                : null,
                            child: user.avatarUrl.isEmpty
                                ? Icon(
                                    isSignedIn
                                        ? Icons.person_rounded
                                        : Icons.person_outline_rounded,
                                    size: 22,
                                    color: theme.colorScheme.primary,
                                  )
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isSignedIn
                                      ? (user.username.isNotEmpty
                                          ? user.username
                                          : 'N网已登录用户')
                                      : '未登录 Nexus Mods',
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(height: 3),
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: user.isPremium
                                            ? Colors.amber
                                                .withValues(alpha: 0.2)
                                            : theme.colorScheme
                                                .secondaryContainer,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        user.membershipLabel,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: user.isPremium
                                              ? Colors.orange.shade900
                                              : theme.colorScheme
                                                  .onSecondaryContainer,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          if (!isSignedIn)
                            FilledButton.icon(
                              onPressed: _showLoginSheet,
                              icon: const Icon(Icons.login_rounded, size: 16),
                              label: const Text('登录 N 网'),
                            )
                          else
                            PopupMenuButton<String>(
                              onSelected: (v) async {
                                if (v == 'switch') {
                                  await _showLoginSheet();
                                } else if (v == 'logout') {
                                  final prevName = user.displayAccountLabel;
                                  NexusWebViewPage.resetSilentSession();
                                  WindowsNexusWebViewPage.resetSilentSession();
                                  await widget.settingsService.logoutUser();
                                  widget.apiService.applySettings(
                                    widget.settingsService.settings,
                                  );
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        '已退出「$prevName」，该账号的收藏、历史与下载记录已安全封存，重新登录即可恢复。',
                                      ),
                                    ),
                                  );
                                }
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: 'switch',
                                  child: Text('切换 / 补充登录'),
                                ),
                                PopupMenuItem(
                                  value: 'logout',
                                  child: Text('退出登录'),
                                ),
                              ],
                              child: const Chip(
                                label: Text('账号管理'),
                                avatar: Icon(Icons.manage_accounts, size: 16),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 2. 收藏清单 / 下载管理 / 浏览历史
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor:
                                Colors.redAccent.withValues(alpha: 0.14),
                            child: const Icon(
                              Icons.favorite_rounded,
                              size: 18,
                              color: Colors.redAccent,
                            ),
                          ),
                          title: const Text(
                            '收藏清单',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '已收藏 ${widget.settingsService.favoriteItems.length} 个 MOD',
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openFavoritesPage,
                        ),
                        const Divider(height: 1, indent: 14, endIndent: 14),
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: Badge(
                            isLabelVisible: activeCount > 0,
                            label: Text('$activeCount'),
                            child: CircleAvatar(
                              radius: 17,
                              backgroundColor:
                                  theme.colorScheme.primaryContainer,
                              child: Icon(
                                Icons.download_rounded,
                                size: 18,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                          title: const Text(
                            '下载管理',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            activeCount > 0
                                ? '正在下载 $activeCount 个 · 已完成 $completedCount 个'
                                : '已完成 $completedCount 个 MOD 压缩包',
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openDownloadManager,
                        ),
                        const Divider(height: 1, indent: 14, endIndent: 14),
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor:
                                theme.colorScheme.secondaryContainer,
                            child: Icon(
                              Icons.history_rounded,
                              size: 18,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                          title: const Text(
                            '浏览历史',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '已记录 ${widget.settingsService.browsingHistory.length} 条记录',
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openHistoryPage,
                        ),
                        const Divider(height: 1, indent: 14, endIndent: 14),
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor:
                                Colors.blue.withValues(alpha: 0.14),
                            child: Icon(
                              widget.accountSyncService.isSyncing
                                  ? Icons.sync_rounded
                                  : Icons.cloud_sync_outlined,
                              size: 18,
                              color: Colors.blue.shade700,
                            ),
                          ),
                          title: const Text(
                            '账号数据与云同步',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            webDav.isConfigured
                                ? (webDav.autoSync
                                    ? '已绑定坚果云/WebDAV 自动双向同步 · 按账号独立保存'
                                    : '已配置 WebDAV · 点击手动双向同步或导出备份')
                                : '当前按账号独立封存 · 支持坚果云同步与备份迁移',
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openAccountSyncPage,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. 独立「设置」入口（收纳目录适配、翻译与外观、18+开关、代理、缓存维护、检查更新）
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 4,
                      ),
                      leading: Badge(
                        isLabelVisible: hasUpdate,
                        smallSize: 8,
                        backgroundColor: Colors.redAccent,
                        child: CircleAvatar(
                          radius: 17,
                          backgroundColor:
                              theme.colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.settings_rounded,
                            size: 18,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      title: Row(
                        children: [
                          const Text(
                            '设置',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          if (hasUpdate) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.redAccent,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '有新版 v$latestVer',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        hasUpdate
                            ? '检测到新版本 v$latestVer，点击前往检查更新'
                            : 'SMAPI 适配、翻译外观、代理、缓存与检查更新',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _openSettingsPage,
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 4. 「支持作者」与「反馈 Bug」入口
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor:
                                Colors.amber.withValues(alpha: 0.2),
                            child: Icon(
                              Icons.volunteer_activism_rounded,
                              size: 18,
                              color: Colors.amber.shade900,
                            ),
                          ),
                          title: const Text(
                            '支持作者',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text('请开发者喝杯星之果实酒吧的啤酒 🍺'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openSponsorPage,
                        ),
                        const Divider(height: 1, indent: 14, endIndent: 14),
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor:
                                Colors.teal.withValues(alpha: 0.16),
                            child: Icon(
                              Icons.bug_report_outlined,
                              size: 18,
                              color: Colors.teal.shade700,
                            ),
                          ),
                          title: const Text(
                            '反馈 Bug 与建议',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text('免账号软件内直投反馈，自动附带脱敏日志'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _openFeedbackPage,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
