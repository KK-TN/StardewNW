import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/app_update_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/system_proxy_service.dart';
import '../../services/translation_service.dart';
import 'feedback_page.dart';

/// 独立「设置」子页面（从「我的 → 设置」进入）
/// 收纳：SMAPI / Windows 目录适配、翻译与显示偏好、18+ 认证、网络代理、数据缓存维护
class AppSettingsPage extends StatefulWidget {
  const AppSettingsPage({
    super.key,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.updateService,
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final AppUpdateService updateService;

  @override
  State<AppSettingsPage> createState() => _AppSettingsPageState();
}

class _AppSettingsPageState extends State<AppSettingsPage> {
  late TextEditingController _proxyHostCtrl;
  late TextEditingController _proxyPortCtrl;
  late TextEditingController _modsDirCtrl;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    _proxyHostCtrl = TextEditingController(text: s.proxyHost);
    _proxyPortCtrl = TextEditingController(text: s.proxyPort);
    _modsDirCtrl = TextEditingController(text: s.gameModsDir);
  }

  @override
  void dispose() {
    _proxyHostCtrl.dispose();
    _proxyPortCtrl.dispose();
    _modsDirCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveSettingsInputs() async {
    final next = widget.settingsService.settings.copyWith(
      proxyHost: _proxyHostCtrl.text.trim(),
      proxyPort: _proxyPortCtrl.text.trim(),
      gameModsDir: _modsDirCtrl.text.trim(),
    );
    await widget.settingsService.updateSettings(next);
    widget.apiService.applySettings(next);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('设置已保存并生效')),
    );
  }

  Future<void> _pickModsDir() async {
    final selected = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择星露谷物语 Mods 文件夹',
    );
    if (selected != null && selected.isNotEmpty) {
      _modsDirCtrl.text = selected;
      await _saveSettingsInputs();
    }
  }

  Future<void> _autoDetectModsDir() async {
    final detected = await widget.installerService.detectWindowsModsDir();
    if (!mounted) return;
    if (detected != null) {
      _modsDirCtrl.text = detected;
      await _saveSettingsInputs();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未在常见路径找到星露谷 Mods 目录，请手动选择。')),
      );
    }
  }

  /// 检查 GitHub Releases 最新版本，并在软件内直接提供进度下载与安装引导
  Future<void> _checkForUpdates({bool openCachedIfAvailable = false}) async {
    if (_checkingUpdate) return;

    // 若后台静默检测已发现新版本，用户点「立即更新」可直接弹窗免去重复等待
    final cached = widget.updateService.latestRelease;
    if (openCachedIfAvailable && cached != null && cached.hasUpdate) {
      await _showUpdateDialog(widget.updateService, cached);
      return;
    }

    setState(() => _checkingUpdate = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final info = await widget.updateService.checkForUpdate();
      if (!mounted) return;
      if (!info.hasUpdate) {
        messenger.showSnackBar(
          SnackBar(
            content: Text('当前已是最新版本（v${info.currentVersion}）'),
          ),
        );
        return;
      }
      await _showUpdateDialog(widget.updateService, info);
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('检查更新失败，请检查网络或代理设置：$e')),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// 将 Release Markdown 列表渲染为清晰的「标题加粗 + 正文」要点样式
  Widget _buildReleaseNotesView(ThemeData theme, String rawNotes) {
    final lines = rawNotes
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) {
      return const Text('包含新功能与体验优化。', style: TextStyle(fontSize: 12.2));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: lines.map((line) {
        final isBullet = line.startsWith('- ') || line.startsWith('* ');
        final clean = isBullet ? line.substring(2).trim() : line;
        final boldMatch =
            RegExp(r'^\*\*(.+?)\*\*\s*[:：]?\s*(.*)$').firstMatch(clean);
        final Widget textWidget;
        if (boldMatch != null) {
          final head = boldMatch.group(1)!.trim();
          final body = boldMatch.group(2)!.trim();
          textWidget = Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: 12.2,
                height: 1.48,
                color: theme.colorScheme.onSurface,
              ),
              children: [
                TextSpan(
                  text: head,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (body.isNotEmpty) TextSpan(text: '：$body'),
              ],
            ),
          );
        } else {
          textWidget = Text(
            clean.replaceAll('**', ''),
            style: const TextStyle(fontSize: 12.2, height: 1.48),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isBullet)
                Padding(
                  padding: const EdgeInsets.only(top: 1, right: 6),
                  child: Text(
                    '•',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
              Expanded(child: textWidget),
            ],
          ),
        );
      }).toList(),
    );
  }

  Future<void> _showUpdateDialog(
    AppUpdateService updateService,
    AppReleaseInfo info,
  ) async {
    bool downloading = false;
    double progress = 0;
    String? errorText;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          final canInAppDownload =
              info.downloadUrl != null && info.downloadUrl!.isNotEmpty;
          return AlertDialog(
            title: Row(
              children: [
                Icon(
                  Icons.system_update_rounded,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('发现新版本 v${info.latestVersion}'),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前版本：v${info.currentVersion}  →  最新版本：v${info.latestVersion}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 14,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        '本次更新内容',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 210),
                    child: SingleChildScrollView(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(10, 9, 10, 4),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: _buildReleaseNotesView(theme, info.releaseNotes),
                      ),
                    ),
                  ),
                  if (downloading) ...[
                    const SizedBox(height: 14),
                    LinearProgressIndicator(
                      value: progress > 0 ? progress : null,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      progress > 0
                          ? '正在下载安装包... ${(progress * 100).toStringAsFixed(1)}%'
                          : '正在连接 GitHub 下载服务器...',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errorText!,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: downloading ? null : () => Navigator.pop(ctx),
                child: const Text('暂不更新'),
              ),
              OutlinedButton(
                onPressed: downloading
                    ? null
                    : () => launchUrl(
                          Uri.parse(info.htmlUrl),
                          mode: LaunchMode.externalApplication,
                        ),
                child: const Text('前往发布页'),
              ),
              if (canInAppDownload)
                FilledButton.icon(
                  onPressed: downloading
                      ? null
                      : () async {
                          setDialogState(() {
                            downloading = true;
                            progress = 0;
                            errorText = null;
                          });
                          try {
                            final savedFile =
                                await updateService.downloadAndApplyUpdate(
                              release: info,
                              onProgress: (p) {
                                if (ctx.mounted) {
                                  setDialogState(() => progress = p);
                                }
                              },
                            );
                            if (!ctx.mounted) return;
                            Navigator.pop(ctx);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  Platform.isAndroid
                                      ? '安装包已下载完成，正在拉起系统覆盖安装...'
                                      : '新版已下载（${savedFile.path}），正在自动更新并重启，或解压覆盖即可！',
                                ),
                                duration: const Duration(seconds: 5),
                              ),
                            );
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() {
                                downloading = false;
                                errorText = '下载失败：$e';
                              });
                            }
                          }
                        },
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text(
                    Platform.isAndroid ? '立即下载安装' : '立即下载新版',
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable:
          Listenable.merge([widget.settingsService, widget.updateService]),
      builder: (context, _) {
        final s = widget.settingsService.settings;
        final hasUpdate = widget.updateService.hasAvailableUpdate;
        final latestVer =
            widget.updateService.latestRelease?.latestVersion ?? '';
        final theme = Theme.of(context);

        return Scaffold(
          appBar: AppBar(title: const Text('设置')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
                children: [
                  // 1. SMAPI 手机版 / Windows 目录适配
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            Platform.isAndroid
                                ? 'Android SMAPI 手机版安装适配'
                                : 'Windows 星露谷 Mods 目录绑定',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _modsDirCtrl,
                            decoration: InputDecoration(
                              labelText: '游戏 Mods 文件夹路径',
                              hintText: Platform.isAndroid
                                  ? ModInstallerService
                                      .androidSmapiDefaultModsPath
                                  : r'例如：D:\SteamLibrary\steamapps\common\Stardew Valley\Mods',
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: _pickModsDir,
                                icon: const Icon(Icons.folder_open_rounded,
                                    size: 16),
                                label: const Text('选择文件夹'),
                              ),
                              if (Platform.isWindows)
                                OutlinedButton.icon(
                                  onPressed: _autoDetectModsDir,
                                  icon: const Icon(Icons.search_rounded,
                                      size: 16),
                                  label: const Text('自动检测目录'),
                                ),
                              FilledButton(
                                onPressed: _saveSettingsInputs,
                                child: const Text('保存路径'),
                              ),
                            ],
                          ),
                          if (Platform.isAndroid) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.secondaryContainer
                                    .withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '默认已适配 SMAPI 手机版（大写 Mods 目录）：\n'
                                '/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods\n'
                                '在「本地模组」连接 Shizuku 后即可免配置直接读写并一键装入游戏。',
                                style: TextStyle(fontSize: 11.5, height: 1.45),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 2. 翻译、显示与内容分级偏好
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '翻译与显示偏好',
                            style: theme.textTheme.titleMedium,
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('自动即时翻译为中文'),
                            subtitle: const Text('零配置自动翻译标题、简报、长文与文件说明'),
                            value: s.autoTranslate,
                            onChanged: (v) => widget.settingsService
                                .updateSettings(s.copyWith(autoTranslate: v)),
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('深色护眼主题'),
                            value: s.darkMode,
                            onChanged: (v) => widget.settingsService
                                .updateSettings(s.copyWith(darkMode: v)),
                          ),
                          const Divider(height: 14),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('跟随系统默认字体大小'),
                            subtitle: Text(
                              s.followSystemFont
                                  ? '当前已同步手机/电脑系统默认字号'
                                  : '已关闭，当前使用自定义缩放 ${(s.fontScale * 100).round()}%',
                            ),
                            value: s.followSystemFont,
                            onChanged: (v) => widget.settingsService
                                .updateSettings(s.copyWith(followSystemFont: v)),
                          ),
                          if (!s.followSystemFont) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 4, bottom: 2),
                              child: Row(
                                children: [
                                  Text(
                                    '手动调节字体大小',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Spacer(),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.primaryContainer
                                          .withValues(alpha: 0.7),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '${(s.fontScale * 100).round()}%',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: theme
                                            .colorScheme.onPrimaryContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Row(
                              children: [
                                const Text('小', style: TextStyle(fontSize: 11)),
                                Expanded(
                                  child: Slider(
                                    value: s.fontScale.clamp(0.80, 1.30),
                                    min: 0.80,
                                    max: 1.30,
                                    divisions: 10,
                                    label: '${(s.fontScale * 100).round()}%',
                                    onChanged: (val) {
                                      final rounded =
                                          (val * 20).round() / 20.0;
                                      widget.settingsService.updateSettings(
                                        s.copyWith(fontScale: rounded),
                                      );
                                    },
                                  ),
                                ),
                                const Text('大', style: TextStyle(fontSize: 15)),
                              ],
                            ),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final preset in const [
                                  (label: '偏小 85%', val: 0.85),
                                  (label: '紧凑 90%', val: 0.90),
                                  (label: '标准 100%', val: 1.00),
                                  (label: '较大 115%', val: 1.15),
                                ])
                                  ChoiceChip(
                                    label: Text(
                                      preset.label,
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    selected:
                                        (s.fontScale - preset.val).abs() < 0.01,
                                    onSelected: (_) => widget.settingsService
                                        .updateSettings(
                                      s.copyWith(fontScale: preset.val),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.5),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '字体预览：星露谷NW 模组广场与本地模组文字大小将实时同步生效。',
                                style: TextStyle(fontSize: 13),
                              ),
                            ),
                          ],
                          const Divider(height: 14),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('显示成人限制内容（需年满 18 岁）'),
                            subtitle: const Text('开启后展示 N 网星露谷全站含成人标记的全部 MOD'),
                            value: s.showAdultContent,
                            onChanged: (v) async {
                              if (!v) {
                                final next =
                                    s.copyWith(showAdultContent: false);
                                await widget.settingsService
                                    .updateSettings(next);
                                widget.apiService.applySettings(next);
                                return;
                              }
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('18+ 成人内容确认'),
                                  content: const Text(
                                    '开启后将展示 Nexus Mods 上标记为成人限制（Adult Content）的星露谷 MOD。请确认你已年满 18 周岁。',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('取消'),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, true),
                                      child: const Text('我已满 18 岁，确认开启'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed == true) {
                                final next =
                                    s.copyWith(showAdultContent: true);
                                await widget.settingsService
                                    .updateSettings(next);
                                widget.apiService.applySettings(next);
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. 网络与代理设置
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '网络与代理设置',
                            style: theme.textTheme.titleMedium,
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('启用自定义 HTTP 代理'),
                            subtitle: const Text('默认直连；如使用非全局/TUN 代理可开启'),
                            value: s.useCustomProxy,
                            onChanged: (v) async {
                              final next = s.copyWith(useCustomProxy: v);
                              await widget.settingsService.updateSettings(next);
                              widget.apiService.applySettings(next);
                            },
                          ),
                          if (Platform.isWindows && !s.useCustomProxy) ...[
                            Builder(
                              builder: (ctx) {
                                final sysProxy = SystemProxyService
                                    .detectWindowsSystemProxy();
                                final detected =
                                    sysProxy != null && sysProxy.isNotEmpty;
                                return Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(top: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (detected
                                            ? const Color(0xFF1B8A5A)
                                            : theme.colorScheme.outline)
                                        .withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        detected
                                            ? Icons.check_circle_outline_rounded
                                            : Icons.info_outline_rounded,
                                        size: 15,
                                        color: detected
                                            ? const Color(0xFF1B8A5A)
                                            : theme.colorScheme.outline,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          detected
                                              ? '已自动接管 Windows 系统代理：$sysProxy（无需手动填端口）'
                                              : '当前未开启 Windows 系统代理（如开 TUN 全局模式则直连即可）',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: detected
                                                ? const Color(0xFF1B8A5A)
                                                : theme.colorScheme
                                                    .onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '重新检测系统代理',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 16,
                                        ),
                                        onPressed: () {
                                          SystemProxyService
                                              .detectWindowsSystemProxy(
                                            forceRefresh: true,
                                          );
                                          widget.apiService.applySettings(s);
                                          setState(() {});
                                        },
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                          if (s.useCustomProxy) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  flex: 2,
                                  child: TextField(
                                    controller: _proxyHostCtrl,
                                    decoration: const InputDecoration(
                                      labelText: '代理地址',
                                      hintText: '127.0.0.1',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _proxyPortCtrl,
                                    decoration: const InputDecoration(
                                      labelText: '端口',
                                      hintText: '7890',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed: _saveSettingsInputs,
                                  child: const Text('应用'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 4. 数据与缓存维护
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '数据与缓存维护',
                            style: theme.textTheme.titleMedium,
                          ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('SMAPI 1.6 与手机端兼容库'),
                            subtitle: Text(
                              widget.compatService.isLoaded
                                  ? '已加载 ${widget.compatService.totalEntries} 条官方 1.6 记录 · ${widget.compatService.androidTrackedEntries} 条安卓社区实测'
                                  : '尚未加载，请检查网络后点击同步',
                            ),
                            trailing: OutlinedButton(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await widget.compatService
                                    .init(forceRefresh: true);
                                if (!mounted) return;
                                setState(() {});
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '已同步 ${widget.compatService.totalEntries} 条兼容性记录',
                                    ),
                                  ),
                                );
                              },
                              child: const Text('同步'),
                            ),
                          ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('清理中文翻译缓存'),
                            subtitle: const Text('清空本地译文缓存，下次浏览将重新翻译'),
                            trailing: OutlinedButton(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await widget.translationService.clearCache();
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('翻译缓存已清理')),
                                );
                              },
                              child: const Text('清理'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 5. 关于与检查更新（最底部）
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '关于与版本更新',
                            style: theme.textTheme.titleMedium,
                          ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Badge(
                              isLabelVisible: hasUpdate,
                              smallSize: 8,
                              backgroundColor: Colors.redAccent,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.asset(
                                  'assets/icon/app_icon.png',
                                  width: 34,
                                  height: 34,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            title: Row(
                              children: [
                                const Text(
                                  '检查更新',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                                if (hasUpdate) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: Colors.redAccent,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              hasUpdate
                                  ? '当前 v${AppUpdateService.currentVersion}  →  发现新版本 v$latestVer'
                                  : '星露谷NW v${AppUpdateService.currentVersion} · 自动检测并升级新版',
                              style: hasUpdate
                                  ? const TextStyle(
                                      color: Colors.redAccent,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : null,
                            ),
                            trailing: hasUpdate
                                ? FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Colors.redAccent,
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: _checkingUpdate
                                        ? null
                                        : () => _checkForUpdates(
                                              openCachedIfAvailable: true,
                                            ),
                                    child: Text('更新 v$latestVer'),
                                  )
                                : FilledButton.tonal(
                                    onPressed: _checkingUpdate
                                        ? null
                                        : () => _checkForUpdates(),
                                    child: _checkingUpdate
                                        ? const SizedBox(
                                            width: 15,
                                            height: 15,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Text('检查更新'),
                                  ),
                          ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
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
                            title: const Text('反馈 Bug 与建议'),
                            subtitle: const Text('软件内直接提交反馈，无需注册账号'),
                            trailing: const Icon(Icons.chevron_right_rounded,
                                size: 18),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => FeedbackPage(
                                  settingsService: widget.settingsService,
                                  dio: widget.apiService.dio,
                                ),
                              ),
                            ),
                          ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              radius: 17,
                              backgroundColor:
                                  theme.colorScheme.surfaceContainerHighest,
                              child: Icon(
                                Icons.code_rounded,
                                size: 18,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            title: const Text('开源仓库'),
                            subtitle:
                                const Text('github.com/KK-TN/StardewNW（MIT 协议）'),
                            trailing: const Icon(Icons.open_in_new_rounded,
                                size: 17),
                            onTap: () => launchUrl(
                              Uri.parse('https://github.com/KK-TN/StardewNW'),
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                        ],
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
}
