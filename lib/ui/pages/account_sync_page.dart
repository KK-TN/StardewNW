import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/mod_models.dart';
import '../../services/account_sync_service.dart';
import '../../services/settings_service.dart';

/// 账号数据分仓与云同步管理页面（坚果云 WebDAV + 本地备份导入导出 + N网官方关注同步）
class AccountSyncPage extends StatefulWidget {
  const AccountSyncPage({
    super.key,
    required this.settingsService,
    required this.syncService,
  });

  final SettingsService settingsService;
  final AccountSyncService syncService;

  @override
  State<AccountSyncPage> createState() => _AccountSyncPageState();
}

class _AccountSyncPageState extends State<AccountSyncPage> {
  late TextEditingController _urlCtrl;
  late TextEditingController _userCtrl;
  late TextEditingController _passCtrl;
  late TextEditingController _dirCtrl;

  bool _obscurePass = true;
  bool _testing = false;
  bool _syncingNexus = false;

  @override
  void initState() {
    super.initState();
    final cfg = widget.settingsService.webDavConfig;
    _urlCtrl = TextEditingController(text: cfg.serverUrl);
    _userCtrl = TextEditingController(text: cfg.username);
    _passCtrl = TextEditingController(text: cfg.password);
    _dirCtrl = TextEditingController(text: cfg.remoteDir);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _dirCtrl.dispose();
    super.dispose();
  }

  WebDavSyncConfig _collectDraftConfig() {
    return widget.settingsService.webDavConfig.copyWith(
      serverUrl: _urlCtrl.text.trim(),
      username: _userCtrl.text.trim(),
      password: _passCtrl.text.trim(),
      remoteDir: _dirCtrl.text.trim().isEmpty ? 'StardewNW' : _dirCtrl.text.trim(),
    );
  }

  Future<void> _saveWebDavConfig({bool showToast = true}) async {
    final next = _collectDraftConfig();
    await widget.settingsService.updateWebDavConfig(next);
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('WebDAV 云同步配置已保存')),
      );
    }
  }

  Future<void> _testConnection() async {
    setState(() => _testing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final draft = _collectDraftConfig();
      await widget.settingsService.updateWebDavConfig(draft);
      final msg = await widget.syncService.testWebDavConnection(draft);
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('测试失败：$e')));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _syncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _saveWebDavConfig(showToast: false);
      final stats = await widget.syncService.syncWithWebDav();
      if (!mounted) return;
      final detail = stats.totalAdded > 0
          ? '从云端合并：+${stats.addedFavorites} 收藏、+${stats.addedHistory} 历史、+${stats.addedDownloads} 下载记录'
          : '本地与云端已是最新一致状态';
      messenger.showSnackBar(SnackBar(content: Text('双向同步成功！$detail')));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('同步失败：$e')));
    }
  }

  Future<void> _exportBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final path = await widget.syncService.exportBackupToFile();
      if (!mounted || path == null) return;
      messenger.showSnackBar(
        SnackBar(content: Text('备份已导出：$path')),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('导出失败：$e')));
    }
  }

  Future<void> _importBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final stats = await widget.syncService.importBackupFromFile();
      if (!mounted || stats == null) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '导入成功！新增合并 ${stats.addedFavorites} 条收藏、${stats.addedHistory} 条历史、${stats.addedDownloads} 条下载记录',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  Future<void> _syncNexusTracked() async {
    setState(() => _syncingNexus = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final added = await widget.syncService.syncNexusTrackedMods();
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            added > 0
                ? '已从 N 网官方云端关注同步 $added 个星露谷 MOD 到收藏清单！'
                : '你的 N 网官方云端关注均已在本地收藏清单中，无需重复添加。',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _syncingNexus = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable:
          Listenable.merge([widget.settingsService, widget.syncService]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final user = widget.settingsService.userProfile;
        final cfg = widget.settingsService.webDavConfig;
        final syncing = widget.syncService.isSyncing;
        final lastSyncText = cfg.lastSyncedAt != null
            ? DateFormat('yyyy-MM-dd HH:mm:ss')
                .format(cfg.lastSyncedAt!.toLocal())
            : '尚未同步';

        return Scaffold(
          appBar: AppBar(title: const Text('账号数据与云同步')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
                children: [
                  // 1. 当前账号独立数据仓概览
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.account_box_rounded,
                                size: 20,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '当前数据仓：${user.displayAccountLabel}',
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  widget.settingsService.activeAccountKey,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color:
                                        theme.colorScheme.onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '收藏清单、浏览历史与下载记录均按账号独立分仓保存。退出登录后当前账号数据自动封存绝不丢失，重新登录即刻恢复，不同 N 网账号之间互不串台。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _statChip(
                                context,
                                Icons.favorite_rounded,
                                '收藏 ${widget.settingsService.favoriteItems.length}',
                                Colors.redAccent,
                              ),
                              _statChip(
                                context,
                                Icons.history_rounded,
                                '历史 ${widget.settingsService.browsingHistory.length}',
                                theme.colorScheme.primary,
                              ),
                              _statChip(
                                context,
                                Icons.download_done_rounded,
                                '下载记录 ${widget.settingsService.downloads.length}',
                                const Color(0xFF1B8A5A),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 2. 坚果云 / WebDAV 自动云同步卡片
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.cloud_sync_rounded,
                                size: 20,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '坚果云 / WebDAV 跨设备云同步',
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                              TextButton(
                                onPressed: () {
                                  _urlCtrl.text =
                                      'https://dav.jianguoyun.com/dav/';
                                  _dirCtrl.text = 'StardewNW';
                                  setState(() {});
                                },
                                child: const Text('填入坚果云默认地址'),
                              ),
                            ],
                          ),
                          Text(
                            '零后端直连你的个人云盘，按账号分文件存储（account_${widget.settingsService.activeAccountKey}.json），电脑与手机登录同一 N 网账号即可自动互通收藏、历史与下载清单。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _urlCtrl,
                            decoration: const InputDecoration(
                              labelText: 'WebDAV 服务器地址',
                              hintText: 'https://dav.jianguoyun.com/dav/',
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _userCtrl,
                                  decoration: const InputDecoration(
                                    labelText: '云盘账号（如坚果云注册邮箱）',
                                    hintText: 'name@example.com',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 130,
                                child: TextField(
                                  controller: _dirCtrl,
                                  decoration: const InputDecoration(
                                    labelText: '同步目录名',
                                    hintText: 'StardewNW',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _passCtrl,
                            obscureText: _obscurePass,
                            decoration: InputDecoration(
                              labelText: '应用专用密码（非登录密码）',
                              hintText: '在坚果云安全选项中生成的应用密码',
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscurePass
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 18,
                                ),
                                onPressed: () => setState(
                                  () => _obscurePass = !_obscurePass,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('开启自动双向云同步'),
                            subtitle: Text(
                              '登录账号、收藏或下载变更后静默同步 · 上次同步：$lastSyncText',
                            ),
                            value: cfg.autoSync,
                            onChanged: (v) async {
                              final next =
                                  _collectDraftConfig().copyWith(autoSync: v);
                              await widget.settingsService
                                  .updateWebDavConfig(next);
                              if (v && next.isConfigured) {
                                _syncNow();
                              }
                            },
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: syncing ? null : _syncNow,
                                icon: syncing
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(Icons.sync_rounded, size: 16),
                                label: Text(syncing ? '正在双向同步...' : '立即双向同步'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _testing ? null : _testConnection,
                                icon: _testing
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.wifi_tethering_rounded,
                                        size: 16),
                                label: const Text('测试连接'),
                              ),
                              OutlinedButton(
                                onPressed: () => _saveWebDavConfig(),
                                child: const Text('保存配置'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                              '30 秒免费获取坚果云 WebDAV 应用密码教程',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            children: [
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: theme
                                      .colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.5),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      '1. 注册并登录免费版坚果云官网（jianguoyun.com）；\n'
                                      '2. 点击右上角头像 →「账户信息」→「安全选项」；\n'
                                      '3. 下滑找到「第三方应用管理」→ 点击「添加应用」，名称填「星露谷NW」，点生成密码；\n'
                                      '4. 将坚果云邮箱账号与生成的那串应用密码填到上方即可在电脑与手机间永久免费自动同步！',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        height: 1.55,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton.icon(
                                      onPressed: () => launchUrl(
                                        Uri.parse(
                                          'https://www.jianguoyun.com/d/home#/safety',
                                        ),
                                        mode: LaunchMode.externalApplication,
                                      ),
                                      icon: const Icon(Icons.open_in_new,
                                          size: 14),
                                      label: const Text('打开坚果云安全选项页面'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. 本地文件一键导出 / 导入备份（无需注册任何云盘）
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '本地备份与换机迁移（免云盘）',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '将当前账号的收藏清单、浏览历史与下载记录打包成单个 .json 备份文件，换手机或发给电脑一键导入即可无损合并恢复。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: _exportBackup,
                                icon: const Icon(Icons.upload_file_rounded,
                                    size: 16),
                                label: const Text('导出账号备份 (.json)'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _importBackup,
                                icon: const Icon(Icons.download_rounded,
                                    size: 16),
                                label: const Text('从备份文件导入恢复'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 4. N 网官方云端关注同步（API Key 用户专享）
                  Card(
                    child: ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      leading: CircleAvatar(
                        radius: 17,
                        backgroundColor: Colors.orange.withValues(alpha: 0.16),
                        child: Icon(
                          Icons.bookmarks_outlined,
                          size: 18,
                          color: Colors.orange.shade800,
                        ),
                      ),
                      title: const Text(
                        '同步 N 网官方云端关注（Tracked Mods）',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        widget.settingsService.settings.nexusApiKey.isNotEmpty
                            ? '将你在 N 网官网点击 Track 关注的星露谷 MOD 拉入收藏清单'
                            : '需先在「我的 → 登录 N 网」中绑定个人 API Key 即可使用',
                      ),
                      trailing: OutlinedButton(
                        onPressed: _syncingNexus ? null : _syncNexusTracked,
                        child: _syncingNexus
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('拉取同步'),
                      ),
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

  Widget _statChip(
    BuildContext context,
    IconData icon,
    String text,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
