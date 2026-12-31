import 'package:material_ui/material_ui.dart';
import 'services/download_manager_service.dart';
import 'services/mod_installer_service.dart';
import 'services/nexus_api_service.dart';
import 'services/settings_service.dart';
import 'services/smapi_compat_service.dart';
import 'services/translation_service.dart';
import 'ui/pages/home_page.dart';
import 'ui/theme/stardew_theme.dart';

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

  // 后台异步加载翻译缓存与 SMAPI 兼容性库，不阻塞首屏启动
  await translationService.init();
  compatService.init();

  runApp(
    StardewNwApp(
      settingsService: settingsService,
      apiService: apiService,
      compatService: compatService,
      translationService: translationService,
      installerService: installerService,
      downloadManager: downloadManager,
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
        return MaterialApp(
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
          ),
        );
      },
    );
  }
}
