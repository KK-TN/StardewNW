import 'package:material_ui/material_ui.dart';
import 'services/account_sync_service.dart';
import 'services/announcement_service.dart';
import 'services/app_update_service.dart';
import 'services/download_manager_service.dart';
import 'services/mod_installer_service.dart';
import 'services/nexus_api_service.dart';
import 'services/settings_service.dart';
import 'services/smapi_compat_service.dart';
import 'services/translation_service.dart';
import 'ui/pages/home_page.dart';
import 'ui/theme/stardew_theme.dart';

/// 全局根导航键：确保浮在任意页面的 SnackBar 操作按钮（如「查看进度」）在原页面返回销毁后仍可正常跳转
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final settingsService = SettingsService();
  await settingsService.init();

  final apiService = NexusApiService();
  apiService.applySettings(settingsService.settings);

  final compatService = SmapiCompatService(apiService.dio);
  final translationService = TranslationService(apiService.dio);
  final installerService = ModInstallerService(apiService);
  final downloadManager = DownloadManagerService(
    api: apiService,
    installer: installerService,
    settings: settingsService,
  );
  final accountSyncService = AccountSyncService(
    settingsService: settingsService,
    apiService: apiService,
  );
  final updateService = AppUpdateService(apiService.dio);
  final announcementService = AnnouncementService(apiService.dio);
  await announcementService.init();

  // 后台异步加载翻译缓存、SMAPI 兼容性库、云端公告；延迟 2 秒静默检查新版本（仅亮小红点不弹窗打扰）
  await translationService.init();
  compatService.init();
  announcementService.refreshInBackground();
  Future.delayed(const Duration(seconds: 2), () {
    updateService.checkInBackground();
  });
  if (settingsService.webDavConfig.autoSync &&
      settingsService.webDavConfig.isConfigured) {
    accountSyncService.syncWithWebDav(silent: true);
  }

  runApp(
    StardewNwApp(
      settingsService: settingsService,
      apiService: apiService,
      compatService: compatService,
      translationService: translationService,
      installerService: installerService,
      downloadManager: downloadManager,
      accountSyncService: accountSyncService,
      updateService: updateService,
      announcementService: announcementService,
    ),
  );
}

/// 星露谷NW 根应用组件
class StardewNwApp extends StatelessWidget {
  const StardewNwApp({
    super.key,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.downloadManager,
    required this.accountSyncService,
    required this.updateService,
    required this.announcementService,
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final DownloadManagerService downloadManager;
  final AccountSyncService accountSyncService;
  final AppUpdateService updateService;
  final AnnouncementService announcementService;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settingsService,
      builder: (context, _) {
        return MaterialApp(
          navigatorKey: rootNavigatorKey,
          title: '星露谷NW',
          debugShowCheckedModeBanner: false,
          theme: StardewTheme.lightTheme(),
          darkTheme: StardewTheme.darkTheme(),
          themeMode: settingsService.settings.darkMode
              ? ThemeMode.dark
              : ThemeMode.light,
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            final isPhone = mq.size.width < 600;
            return MediaQuery(
              data: mq.copyWith(
                textScaler: isPhone
                    ? const TextScaler.linear(0.90)
                    : mq.textScaler,
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: HomePage(
            settingsService: settingsService,
            apiService: apiService,
            compatService: compatService,
            translationService: translationService,
            installerService: installerService,
            downloadManager: downloadManager,
            accountSyncService: accountSyncService,
            updateService: updateService,
            announcementService: announcementService,
          ),
        );
      },
    );
  }
}
