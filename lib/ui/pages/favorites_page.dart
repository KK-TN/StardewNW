import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/download_manager_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import 'mod_detail_page.dart';

/// 收藏清单子页面（从「我的」进入）
class FavoritesPage extends StatelessWidget {
  const FavoritesPage({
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
        final items = settingsService.favoriteItems;
        return Scaffold(
          appBar: AppBar(title: Text('收藏清单 (${items.length})')),
          body: items.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.favorite_border_rounded, size: 52),
                      SizedBox(height: 12),
                      Text('还没有收藏任何 MOD，去广场逛逛吧！'),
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
                                  child: const Icon(Icons.favorite_rounded),
                                ),
                        ),
                        title: Text(
                          (item['name'] ?? '未命名 MOD').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          (item['summary'] ?? '').toString(),
                          maxLines: 2,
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
