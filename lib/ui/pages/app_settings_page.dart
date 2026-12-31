import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';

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
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;

  @override
  State<AppSettingsPage> createState() => _AppSettingsPageState();
}

class _AppSettingsPageState extends State<AppSettingsPage> {
  late TextEditingController _proxyHostCtrl;
  late TextEditingController _proxyPortCtrl;
  late TextEditingController _modsDirCtrl;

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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.settingsService,
      builder: (context, _) {
        final s = widget.settingsService.settings;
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
                            title: const Text('SMAPI 官方兼容性数据库'),
                            subtitle: Text(
                              widget.compatService.isLoaded
                                  ? '已加载 ${widget.compatService.totalEntries} 条官方兼容性记录'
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
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
