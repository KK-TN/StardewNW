import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stardew_nw/models/mod_models.dart';
import 'package:stardew_nw/services/announcement_service.dart';
import 'package:stardew_nw/services/app_update_service.dart';
import 'package:stardew_nw/services/installed_mod_matcher.dart';
import 'package:stardew_nw/services/nexus_api_service.dart';
import 'package:stardew_nw/services/settings_service.dart';
import 'package:stardew_nw/services/smapi_compat_service.dart';
import 'package:stardew_nw/ui/pages/nexus_webview_page.dart';
import 'package:stardew_nw/utils/bbcode_parser.dart';

void main() {
  group('BbcodeParser 解析测试', () {
    test('能正确清洗 BBCode 标签并提取列表与图片', () {
      const sample = '''
[b]Stardew Valley Expanded[/b]
[img]https://example.com/preview1.png[/img]
[list]
[*]Adds 28 new NPCs and 58 locations to explore.
[*]Reimagined vanilla areas and new farm maps.
[/list]
Check [url=https://smapi.io]SMAPI[/url] for updates.
''';
      final images = BbcodeParser.extractImages(sample);
      expect(images, ['https://example.com/preview1.png']);

      final readable = BbcodeParser.toReadableText(sample);
      expect(readable, contains('Stardew Valley Expanded'));
      expect(readable, contains('• Adds 28 new NPCs'));
      expect(readable, contains('SMAPI (https://smapi.io)'));
      expect(readable.contains('[b]'), isFalse);

      final highlights = BbcodeParser.extractKeyHighlights('Summary', sample);
      expect(highlights.length, greaterThanOrEqualTo(2));
    });

    test('能正确将 [spoiler] 与配置行解析为独立折叠块和代码块', () {
      const sample = '''
[size=4]Config Options[/size]
"EnableFeature": true
[spoiler=Changelog]
Fixed a crash in 1.6.
[/spoiler]
''';
      final blocks = BbcodeParser.parseToBlocks(sample);
      expect(blocks.any((b) => b.type == BbcodeBlockType.heading), isTrue);
      expect(blocks.any((b) => b.type == BbcodeBlockType.code), isTrue);
      expect(
        blocks.any(
          (b) => b.type == BbcodeBlockType.spoiler && b.title == 'Changelog',
        ),
        isTrue,
      );
    });
  });

  group('ModCategoryGroup 分类映射测试', () {
    test('能将 N 网原始英文分类正确翻译为中文', () {
      expect(ModCategoryGroup.translateRawCategory('Expansions'), '大型扩展');
      expect(ModCategoryGroup.translateRawCategory('Portraits'), '人物肖像');
      expect(ModCategoryGroup.translateRawCategory('Modding Tools'), '前置与工具');
    });

    test('大类配置包含全部及 7 个核心分组', () {
      expect(ModCategoryGroup.allGroups.length, 8);
      expect(ModCategoryGroup.allGroups.first.id, 'all');
    });
  });

  group('NexusWebViewPage 下载链接拦截测试', () {
    test('能准确识别 N 网 CDN 与压缩包直链，且不误拦普通页面', () {
      expect(
        NexusWebViewPage.isNexusDownloadUrl(
          'https://cf-files.nexusmods.com/cdn/1303/1915/ContentPatcher-2.9.1.zip?md5=abc&expires=123',
        ),
        isTrue,
      );
      expect(
        NexusWebViewPage.isNexusDownloadUrl(
          'https://supporter-files.nexusmods.com/1303/3753/SVE.zip',
        ),
        isTrue,
      );
      expect(
        NexusWebViewPage.isNexusDownloadUrl(
          'https://www.nexusmods.com/stardewvalley/mods/1915?tab=files&file_id=999',
        ),
        isFalse,
      );
    });
  });

  group('AppUpdateService 版本对比测试', () {
    test('能正确比较语义化版本号大小', () {
      expect(AppUpdateService.isVersionNewer('1.6.0', '1.5.0'), isTrue);
      expect(AppUpdateService.isVersionNewer('1.5.1', '1.5.0'), isTrue);
      expect(AppUpdateService.isVersionNewer('2.0.0', '1.9.9'), isTrue);
      expect(AppUpdateService.isVersionNewer('1.6.0', '1.6.0'), isFalse);
      expect(AppUpdateService.isVersionNewer('1.4.9', '1.6.0'), isFalse);
    });
  });

  group('SmapiCompatService 1.6 与 PC/手机端兼容综合判定测试', () {
    test('能准确解析新版官方 JSONC、社区安卓表并输出三级平台适配结论', () {
      final svc = SmapiCompatService(Dio());
      svc.parseJsoncForTest('''
{
  "mods": [
    // 普通正常 C# 模组（无 status 默认为 ok）
    { "name": "Some CSharp Tool", "nexus": 99001 },
    // 明确带 brokeIn 无 unofficialUpdate 默认为 broken
    { "name": "Broken Old Mod", "nexus": 99002, "brokeIn": "Stardew Valley 1.6" },
    // 明确带官方警告不支持 Android
    { "name": "Desktop Only Overlay", "nexus": 99003, "warnings": ["Not compatible with Android"] },
    // 核心白名单 Content Patcher
    { "name": "Content Patcher", "nexus": 1915 }
  ],
  "brokenContentPacks": []
}
''');
      svc.parseAndroidHtmlForTest('''
<table><tbody>
  <tr><td>AtraCore</td><td><span class="not">Not Working</span></td></tr>
  <tr><td>Awesome Mobile Mod</td><td><span class="fully">Fully Working</span></td></tr>
</tbody></table>
''');

      // 1. 纯内容包（不在 C# 库中）-> PC+手机通用
      final contentPack = NexusMod(
        modId: 88888,
        name: 'Cute Portraits',
        summary: 'Anime style portraits',
        description: '',
        author: 'A',
        version: '1.0',
        pictureUrl: '',
        endorsements: 100,
        downloads: 500,
        categoryName: 'Portraits',
        updatedAt: null,
        createdAt: null,
      );
      expect(
        svc.lookupForMod(contentPack).platformSupport,
        ModPlatformSupport.pcAndAndroid,
      );

      // 2. 未在白名单的 C# 代码模组 -> 1.6 兼容 + 含代码·手机慎装
      final csharpMod = svc.lookup(99001);
      expect(csharpMod.status, SmapiCompatStatus.compatible);
      expect(csharpMod.platformSupport, ModPlatformSupport.androidCaution);

      // 3. 仅带 brokeIn -> 已失效
      expect(svc.lookup(99002).status, SmapiCompatStatus.broken);

      // 4. 带不支持 Android 警告 -> 仅限 PC 端
      expect(svc.lookup(99003).platformSupport, ModPlatformSupport.pcOnly);

      // 5. 核心白名单 Content Patcher -> 1.6 兼容 + PC+手机通用
      final cp = svc.lookup(1915);
      expect(cp.status, SmapiCompatStatus.compatible);
      expect(cp.platformSupport, ModPlatformSupport.pcAndAndroid);

      // 6. 命中社区实测表 Not Working -> 仅限 PC 端
      final atra = NexusMod(
        modId: 77777,
        name: 'AtraCore',
        summary: '',
        description: '',
        author: 'A',
        version: '1.0',
        pictureUrl: '',
        endorsements: 10,
        downloads: 10,
        categoryName: 'Modding Tools',
        updatedAt: null,
        createdAt: null,
      );
      expect(svc.lookupForMod(atra).platformSupport, ModPlatformSupport.pcOnly);
    });
  });

  group('SettingsService 按账号独立分仓与云端快照双向合并测试', () {
    test('退出账号数据自动封存、重登100%恢复、多账号严格隔离，且支持跨设备快照合并', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = SettingsService();
      await svc.init();

      const modA = NexusMod(
        modId: 1915,
        name: 'Content Patcher',
        summary: 'Core framework',
        description: '',
        author: 'Pathoschild',
        version: '2.9.0',
        pictureUrl: '',
        endorsements: 1000,
        downloads: 5000,
        categoryName: 'Modding Tools',
        updatedAt: null,
        createdAt: null,
      );
      const modB = NexusMod(
        modId: 3753,
        name: 'Stardew Valley Expanded',
        summary: 'Huge expansion',
        description: '',
        author: 'FlashShifter',
        version: '1.15.0',
        pictureUrl: '',
        endorsements: 2000,
        downloads: 9000,
        categoryName: 'Expansions',
        updatedAt: null,
        createdAt: null,
      );

      // 1. 登录账号 Alice 并写入收藏、浏览历史与下载记录
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: true,
          isWebLoggedIn: true,
          userId: 1001,
          username: 'Alice',
        ),
      );
      await svc.toggleFavorite(modA);
      await svc.recordModVisit(modA, zhTitle: '内容修补程序');
      await svc.addDownloadRecord(
        DownloadedModRecord(
          modId: 1915,
          fileId: 888,
          modName: '内容修补程序',
          fileName: 'ContentPatcher-2.9.0.zip',
          localPath: '/fake/cp.zip',
          downloadedAt: DateTime(2026, 12, 31, 12, 0),
          installed: true,
        ),
      );
      expect(svc.isFavorite(1915), isTrue);
      expect(svc.browsingHistory.length, 1);
      expect(svc.downloads.length, 1);

      // 2. 退出登录后切回游客仓，Alice 的数据不串到游客或他人账号
      await svc.logoutUser();
      expect(svc.activeAccountKey, 'guest');
      expect(svc.isFavorite(1915), isFalse);
      expect(svc.browsingHistory, isEmpty);
      expect(svc.downloads, isEmpty);

      // 3. 登录另一个账号 Bob，严格隔离
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: true,
          isWebLoggedIn: true,
          userId: 2002,
          username: 'Bob',
        ),
      );
      await svc.toggleFavorite(modB);
      expect(svc.isFavorite(3753), isTrue);
      expect(svc.isFavorite(1915), isFalse);

      // 4. 重新登录回 Alice，之前封存的收藏/历史/下载记录 100% 恢复
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: true,
          isWebLoggedIn: true,
          userId: 1001,
          username: 'Alice',
        ),
      );
      expect(svc.isFavorite(1915), isTrue);
      expect(svc.isFavorite(3753), isFalse);
      expect(svc.browsingHistory.length, 1);
      expect(svc.downloads.length, 1);

      // 5. 模拟跨设备（手机端）同步来的云端快照双向智能合并
      final remoteSnapshot = {
        'schemaVersion': 1,
        'accountKey': 'uid_1001',
        'favorites': [
          {
            'modId': 3753,
            'name': 'Stardew Valley Expanded',
            'summary': 'Expansion',
            'savedAt': '2026-12-31T15:00:00Z',
          },
        ],
        'history': [
          {
            'modId': 3753,
            'name': '星露谷扩展',
            'visitedAt': '2026-12-31T15:00:00Z',
          },
        ],
        'downloads': [
          {
            'modId': 3753,
            'fileId': 999,
            'modName': '星露谷扩展',
            'fileName': 'SVE-1.15.zip',
            'localPath': '/other_device/SVE.zip',
            'downloadedAt': '2026-12-31T15:00:00Z',
            'installed': true,
          },
        ],
      };

      final stats = await svc.mergeAccountSnapshot(remoteSnapshot);
      expect(stats.addedFavorites, 1);
      expect(stats.addedHistory, 1);
      expect(stats.addedDownloads, 1);
      expect(svc.favoriteItems.length, 2);
      expect(svc.browsingHistory.length, 2);
      expect(svc.downloads.length, 2);
      // 来自另一台设备的文件在当前磁盘不存在，localPath 应被置空为云端记录以便前端引导重下
      final syncedSve = svc.downloads.firstWhere((d) => d.modId == 3753);
      expect(syncedSve.localPath, isEmpty);
    });
  });

  group('AnnouncementService 逐条独立已读与强弹控制测试', () {
    test('支持多条公告独立标红点、点哪条灭哪条、一键全部已读与单条 forcePopup 强弹', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = AnnouncementService(Dio());
      await svc.init();

      // 首次启动含首期入谷须知公告（id=1, forcePopup=true）：开屏强调弹出一次并亮小红点
      expect(svc.hasUnread, isTrue);
      expect(svc.unreadCount, 1);
      expect(svc.pendingForcePopupAnnouncement?.id, 1);

      // 阅读第 1 条后红点熄灭且不再强弹
      await svc.markRead(1);
      expect(svc.hasUnread, isFalse);
      expect(svc.shouldForcePopup, isFalse);

      // 模拟云端新增两条普通公告 id=2 与 id=3（均为 forcePopup=false）
      svc.applyPayloadJsonForTest('''
{
  "latestId": 3,
  "announcements": [
    { "id": 3, "title": "新公告三", "date": "2027-01-02", "tag": "通知", "forcePopup": false, "content": "Body 3" },
    { "id": 2, "title": "新公告二", "date": "2027-01-01", "tag": "更新", "forcePopup": false, "content": "Body 2" },
    { "id": 1, "title": "入谷须知", "date": "2026-12-31", "tag": "须知", "forcePopup": true, "content": "Body 1" }
  ]
}
''');
      expect(svc.unreadCount, 2);
      expect(svc.isUnread(3), isTrue);
      expect(svc.isUnread(2), isTrue);
      expect(svc.isRead(1), isTrue);
      expect(svc.shouldForcePopup, isFalse);

      // 只点进阅读第 3 条：第 3 条灭红点，第 2 条仍保持未读，外层公告按钮继续亮红点
      await svc.markRead(3);
      expect(svc.isRead(3), isTrue);
      expect(svc.isUnread(2), isTrue);
      expect(svc.unreadCount, 1);
      expect(svc.hasUnread, isTrue);

      // 一键全部已读：外层红点彻底熄灭
      await svc.markAllRead();
      expect(svc.unreadCount, 0);
      expect(svc.hasUnread, isFalse);
    });
  });

  group('InstalledModMatcher 前置依赖已安装状态精准匹配测试', () {
    test('能按 Nexus ID、归一化名称(去括号简称)、已禁用态、SMAPI框架与下载记录准确识别', () {
      const scan = LocalInstalledScanResult(
        scannedDirectory: true,
        smapiDetected: true,
        mods: [
          InstalledModSnapshot(
            folderName: 'ContentPatcher',
            name: 'Content Patcher',
            version: '2.9.0',
            nexusId: 1915,
            enabled: true,
          ),
          InstalledModSnapshot(
            folderName: 'GenericModConfigMenu',
            name: 'Generic Mod Config Menu',
            version: '1.16.0',
            nexusId: 0, // 故意无 ID，测试名称模糊去括号匹配
            enabled: true,
          ),
          InstalledModSnapshot(
            folderName: '.SpaceCore',
            name: 'SpaceCore',
            version: '1.25.0',
            nexusId: 1348,
            enabled: false,
          ),
        ],
      );

      // 1. 精确 ID 命中 -> 已安装 + 版本号
      final cp = InstalledModMatcher.matchRequirement(
        req: const ModRequirement(
          modId: 1915,
          modName: 'Content Patcher',
          notes: '2.0.0',
          url: '',
          externalRequirement: false,
        ),
        localScan: scan,
        installedDownloadModIds: const {},
      );
      expect(cp.state, RequirementInstallState.installed);
      expect(cp.installedVersion, '2.9.0');

      // 2. 无 ID 时按名称去 (GMCM) 括号精准命中 -> 已安装
      final gmcm = InstalledModMatcher.matchRequirement(
        req: const ModRequirement(
          modId: 5098,
          modName: 'Generic Mod Config Menu (GMCM)',
          notes: '',
          url: '',
          externalRequirement: false,
        ),
        localScan: scan,
        installedDownloadModIds: const {},
      );
      expect(gmcm.state, RequirementInstallState.installed);
      expect(gmcm.installedVersion, '1.16.0');

      // 3. 本地存在但被禁用（文件夹带点） -> 已装(已禁用)
      final sc = InstalledModMatcher.matchRequirement(
        req: const ModRequirement(
          modId: 1348,
          modName: 'SpaceCore',
          notes: '',
          url: '',
          externalRequirement: false,
        ),
        localScan: scan,
        installedDownloadModIds: const {},
      );
      expect(sc.state, RequirementInstallState.installedDisabled);

      // 4. SMAPI 主框架 -> 已安装(启动器)
      final smapi = InstalledModMatcher.matchRequirement(
        req: const ModRequirement(
          modId: 2400,
          modName: 'SMAPI - Stardew Modding API',
          notes: '4.0.0',
          url: '',
          externalRequirement: false,
        ),
        localScan: scan,
        installedDownloadModIds: const {},
      );
      expect(smapi.state, RequirementInstallState.smapiReady);

      // 5. 未装且无下载记录 -> 未安装；已下载待装入 -> downloadedPendingInstall；已装 -> installed
      const cbfReq = ModRequirement(
        modId: 21588,
        modName: 'The Return Of Custom Backpack Framework',
        notes: '1.0.0',
        url: '',
        externalRequirement: false,
      );
      expect(
        InstalledModMatcher.matchRequirement(
          req: cbfReq,
          localScan: scan,
          installedDownloadModIds: const {},
        ).state,
        RequirementInstallState.notInstalled,
      );
      expect(
        InstalledModMatcher.matchRequirement(
          req: cbfReq,
          localScan: scan,
          installedDownloadModIds: const {},
          downloadedPendingModIds: const {21588},
        ).state,
        RequirementInstallState.downloadedPendingInstall,
      );
      expect(
        InstalledModMatcher.matchRequirement(
          req: cbfReq,
          localScan: scan,
          installedDownloadModIds: const {21588},
        ).state,
        RequirementInstallState.installed,
      );
    });
  });

  group('NexusApiService 相似 MOD 主题关键词提取测试', () {
    test('能过滤通用停用词并提取出最具区分度的核心主题词', () {
      final kw1 = NexusApiService.extractSimilarityKeywords(
        'The Return Of More Backpack Upgrades (CP 1.6)',
      );
      expect(kw1, containsAll(['Backpack', 'Upgrades']));
      expect(kw1.length, 2);

      final kw2 = NexusApiService.extractSimilarityKeywords('Better Ranching');
      expect(kw2, ['Ranching']);

      final kw3 = NexusApiService.extractSimilarityKeywords(
        'NPC Map Locations',
      );
      expect(kw3.first, 'Locations');
    });
  });
}
