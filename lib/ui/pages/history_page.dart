import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/download_manager_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import 'mod_detail_page.dart';

/// 浏览历史子页面（展示最近浏览过的 MOD，支持点击回看与一键清空）
class HistoryPage extends StatelessWidget {
  const HistoryPage({
    super.key,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.downloadManager,
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final DownloadManagerService downloadManager;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settingsService,
      builder: (context, _) {
        final items = settingsService.browsingHistory;
        return Scaffold(
          appBar: AppBar(
            title: Text('浏览历史 (${items.length})'),
            actions: [
              if (items.isNotEmpty)
                TextButton.icon(
                  onPressed: () async {
                    await settingsService.clearBrowsingHistory();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已清空全部浏览历史')),
                    );
                  },
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('清空'),
                ),
            ],
          ),
          body: items.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.history_rounded, size: 52),
                      SizedBox(height: 12),
                      Text('还没有浏览过任何 MOD'),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, idx) {
                    final item = items[idx];
                    final modId = int.tryParse(item['modId'].toString()) ?? 0;
                    final pic = (item['pictureUrl'] ?? '').toString();
                    final visited = DateTime.tryParse(
                      (item['visitedAt'] ?? '').toString(),
                    );
                    final timeStr = visited != null
                        ? DateFormat('MM-dd HH:mm').format(visited.toLocal())
                        : '';
                    return Card(
                      child: ListTile(
                        leading: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: pic.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: pic,
                                  width: 64,
                                  height: 44,
                                  fit: BoxFit.cover,
                                )
                              : Container(
                                  width: 64,
                                  height: 44,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest,
                                  child: const Icon(Icons.extension_outlined),
                                ),
                        ),
                        title: Text(
                          (item['name'] ?? '未命名 MOD').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          '#$modId  •  ${item['author'] ?? ''}  ${timeStr.isNotEmpty ? '•  $timeStr' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ModDetailPage(
                                modId: modId,
                                settingsService: settingsService,
                                apiService: apiService,
                                compatService: compatService,
                                translationService: translationService,
                                installerService: installerService,
                                downloadManager: downloadManager,
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}
