import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stardew_nw/models/mod_models.dart';
import 'package:stardew_nw/services/announcement_service.dart';
import 'package:stardew_nw/services/app_update_service.dart';
import 'package:stardew_nw/services/asset_patch_service.dart';
import 'package:stardew_nw/services/installed_mod_matcher.dart';
import 'package:stardew_nw/services/local_mod_catalog_service.dart';
import 'package:stardew_nw/services/local_mod_health_service.dart';
import 'package:stardew_nw/services/local_mod_patcher_service.dart';
import 'package:stardew_nw/services/mod_config_editor_service.dart';
import 'package:stardew_nw/services/mod_conflict_service.dart';
import 'package:stardew_nw/services/mod_export_service.dart';
import 'package:stardew_nw/services/mod_localization_service.dart';
import 'package:stardew_nw/services/mod_profile_service.dart';
import 'package:stardew_nw/services/mod_share_list_service.dart';
import 'package:stardew_nw/services/nexus_api_service.dart';
import 'package:stardew_nw/services/settings_service.dart';
import 'package:stardew_nw/services/smapi_compat_service.dart';
import 'package:stardew_nw/services/smapi_log_analyzer_service.dart';
import 'package:stardew_nw/services/system_proxy_service.dart';
import 'package:stardew_nw/services/translation_service.dart';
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

  group('ModConflictService MOD 冲突智能检测测试', () {
    const scan = LocalInstalledScanResult(
      mods: [
        InstalledModSnapshot(
          folderName: "DaisyNiko's Earthy Recolour",
          name: "DaisyNiko's Earthy Recolour",
          version: '1.4.2',
          nexusId: 5255,
          enabled: true,
        ),
        InstalledModSnapshot(
          folderName: 'FreeLove',
          name: 'Free Love',
          version: '1.2.0',
          nexusId: 10021,
          enabled: true,
        ),
        InstalledModSnapshot(
          folderName: 'CustomBackpackFramework',
          name: 'The Return Of Custom Backpack Framework',
          version: '1.0.0',
          nexusId: 21590,
          enabled: true,
        ),
        InstalledModSnapshot(
          folderName: '.BiggerBackpack',
          name: 'Bigger Backpack',
          version: '7.0.0',
          nexusId: 1845,
          enabled: false,
        ),
        InstalledModSnapshot(
          folderName: 'CombineMachines',
          name: 'Combine Machines',
          version: '1.0.0',
          nexusId: 10200,
          enabled: true,
        ),
        InstalledModSnapshot(
          folderName: 'BetterRanching',
          name: 'Better Ranching',
          version: '1.9.0',
          nexusId: 859,
          enabled: true,
        ),
      ],
      smapiDetected: true,
      scannedDirectory: true,
    );

    test('能准确检出经典互斥组、作者原文点名冲突、同名续作冲突，且不误报否定句与必装前置', () {
      // 1. 经典互斥家族（全图调色覆盖冲突）：Vibrant Pastoral Recolor vs 本地已装 Earthy Recolour
      const vpr = NexusMod(
        modId: 6367,
        name: 'Vibrant Pastoral Recolor',
        summary: 'A recolor mod',
        description: 'No known incompatibilities with Better Ranching.',
        author: 'grapeponta',
        version: '1.0.0',
        pictureUrl: '',
        categoryName: 'Visuals and Graphics',
        endorsements: 1000,
        downloads: 5000,
        updatedAt: null,
        createdAt: null,
      );
      final vprHits = ModConflictService.detectConflicts(
        targetMod: vpr,
        localScan: scan,
      );
      expect(vprHits.length, 1);
      expect(vprHits.first.conflictingNexusId, 5255);
      expect(vprHits.first.severity, ModConflictSeverity.medium);
      // 否定句 "No known incompatibilities with Better Ranching." 绝不应误报 Better Ranching

      // 2. 多配偶底层严重冲突：PolyamorySweet vs 本地已装 Free Love
      const poly = NexusMod(
        modId: 20599,
        name: 'PolyamorySweet',
        summary: 'Multi spouse',
        description: 'Incompatible with [url=https://www.nexusmods.com/stardewvalley/mods/10021]Free Love[/url].',
        author: 'ApryllForever',
        version: '1.0.0',
        pictureUrl: '',
        categoryName: 'Gameplay Mechanics',
        endorsements: 800,
        downloads: 4000,
        updatedAt: null,
        createdAt: null,
      );
      final polyHits = ModConflictService.detectConflicts(
        targetMod: poly,
        localScan: scan,
      );
      expect(polyHits.length, 1);
      expect(polyHits.first.conflictingNexusId, 10021);
      expect(polyHits.first.severity, ModConflictSeverity.high);
      expect(polyHits.first.sourceLabel, '作者原文声明');

      // 3. 必装前置豁免 + 已禁用冲突标注：More Backpack Upgrades 需要 21590（绝不误报），与已禁用的 1845 标为已禁用
      const moreBackpack = NexusMod(
        modId: 21591,
        name: 'The Return Of More Backpack Upgrades',
        summary: 'More bags',
        description: '',
        author: 'author',
        version: '1.0.0',
        pictureUrl: '',
        categoryName: 'Gameplay Mechanics',
        endorsements: 500,
        downloads: 2000,
        updatedAt: null,
        createdAt: null,
        requirements: [
          ModRequirement(
            modId: 21590,
            modName: 'The Return Of Custom Backpack Framework',
            notes: '1.0.0',
            url: '',
            externalRequirement: false,
          ),
        ],
      );
      final bagHits = ModConflictService.detectConflicts(
        targetMod: moreBackpack,
        localScan: scan,
      );
      expect(bagHits.any((h) => h.conflictingNexusId == 21590), isFalse);
      final disabledBagHit =
          bagHits.firstWhere((h) => h.conflictingNexusId == 1845);
      expect(disabledBagHit.isCurrentlyDisabled, isTrue);

      // 4. 同名原版 vs 续作分支重复检测：Combine Machines Continued vs 本地已装 Combine Machines
      const combineContinued = NexusMod(
        modId: 25001,
        name: 'Combine Machines Continued',
        summary: 'Continued for 1.6',
        description: 'Does not work with Better Ranching in multiplayer.',
        author: 'dev',
        version: '1.5.0',
        pictureUrl: '',
        categoryName: 'Gameplay Mechanics',
        endorsements: 300,
        downloads: 1200,
        updatedAt: null,
        createdAt: null,
      );
      final combineHits = ModConflictService.detectConflicts(
        targetMod: combineContinued,
        localScan: scan,
      );
      expect(combineHits.any((h) => h.conflictingNexusId == 10200), isTrue);
      expect(combineHits.any((h) => h.conflictingNexusId == 859), isTrue);
    });
  });

  group('TranslationService 多格式批量响应解析测试', () {
    test('能正确解析 sl=auto 二维数组、sl=zh-CN 一维数组，并拦截 Google Sorry HTML 风控页', () {
      // 1. sl=auto 多条批量返回：[["译文1","en"], ["译文2","en"]]
      final autoBatch = TranslationService.parseGoogleClientTResponse(
        [
          ['沉浸式农场 2 重制版', 'en'],
          ['爷爷的农场', 'en'],
          ['边境农场', 'en'],
        ],
        3,
      );
      expect(autoBatch, ['沉浸式农场 2 重制版', '爷爷的农场', '边境农场']);

      // 2. sl=zh-CN 指定源语言返回一维数组：["Backpack upgrade", "Automatic fishing"]
      final enBatch = TranslationService.parseGoogleClientTResponse(
        ['Backpack upgrade', 'Automatic fishing'],
        2,
      );
      expect(enBatch, ['Backpack upgrade', 'Automatic fishing']);

      // 3. Google 风控 HTML Sorry 页必须返回 null，触发自动切换备用线路
      final sorryHtml = TranslationService.parseGoogleClientTResponse(
        '<html><head><title>Sorry...</title></head><body>429</body></html>',
        1,
      );
      expect(sorryHtml, isNull);

      // 4. 纯 URL 与已是中文的文本跳过翻译
      final svc = TranslationService(Dio());
      expect(svc.isMostlyChinese('(https://twitter.com/FlashShifter)'), isTrue);
      expect(svc.isMostlyChinese('星露谷物语扩展主文件'), isTrue);
      expect(svc.isMostlyChinese('Immersive Farm 2 Remastered'), isFalse);
    });
  });

  group('AssetPatchService 纯图片/资源覆盖补丁智能识别与覆写测试', () {
    test('能区分标准 SMAPI 模组与纯图片补丁、按关键词精准排序目标 MOD 并成功覆写真实文件', () async {
      // 1. 标准 SMAPI 模组（含 manifest.json）绝不被误判为补丁
      final standard = AssetPatchService.inspectArchiveEntries(const [
        (path: '[CP] MyMod/manifest.json', size: 120),
        (path: '[CP] MyMod/assets/Robin.png', size: 2048),
      ]);
      expect(standard.hasManifest, isTrue);
      expect(standard.isAssetPatch, isFalse);

      // 2. 纯图片补丁（无 manifest.json，外带一层包装目录 + __MACOSX 垃圾文件）准确识别并剥壳
      final patch = AssetPatchService.inspectArchiveEntries(const [
        (path: '__MACOSX/RobinNoTattoo/._Robin.png', size: 50),
        (path: 'RobinNoTattoo/assets/Robin.png', size: 4096),
      ]);
      expect(patch.hasManifest, isFalse);
      expect(patch.isAssetPatch, isTrue);
      expect(patch.patchEntries.length, 1);
      expect(patch.patchEntries.first.normalizedRelPath, 'assets/Robin.png');

      // 3. 多个本地肖像 MOD 都有 Robin.png 时，按补丁名称关键词重叠把真正的前置肖像包排在第一位
      final ranked = AssetPatchService.rankCandidates(
        rawModMatches: [
          {
            'folderName': '[CP] Seasonal Cute Characters',
            'name': 'Seasonal Cute Characters',
            'nexusId': 5450,
            'enabled': true,
            'matchedPaths': ['assets/Portraits/Robin.png'],
          },
          {
            'folderName': '[CP] Anime Style Skimpy Portraits',
            'name': 'Anime Style Skimpy Portraits for Non-marriageable NPC',
            'nexusId': 35000,
            'enabled': true,
            'matchedPaths': ['assets/Robin.png'],
          },
        ],
        patchEntries: patch.patchEntries,
        patchModName:
            "Robin's Portrait Without Spade Tattoo - Anime Style Skimpy Portraits",
      );
      expect(ranked.length, 2);
      expect(ranked.first.modFolderName, '[CP] Anime Style Skimpy Portraits');
      expect(ranked.first.mappings.first.targetRelPath, 'assets/Robin.png');
      expect(ranked.first.mappings.first.exactSubpathMatch, isTrue);

      // 4. 真实临时磁盘目录端到端覆盖替换验证
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_patch_');
      try {
        final modsDir = Directory(p.join(tmpDir.path, 'Mods'));
        final targetAssets = Directory(
          p.join(modsDir.path, '[CP] Anime Style Skimpy Portraits', 'assets'),
        );
        await targetAssets.create(recursive: true);
        final origRobin = File(p.join(targetAssets.path, 'Robin.png'));
        await origRobin.writeAsBytes([1, 2, 3, 4]);

        // 构造一个真实补丁 .zip
        final arch = Archive()
          ..addFile(
            ArchiveFile('RobinNoTattoo/assets/Robin.png', 4, [9, 8, 7, 6]),
          );
        final zipFile = File(p.join(tmpDir.path, 'robin_patch.zip'));
        await zipFile.writeAsBytes(ZipEncoder().encode(arch)!);

        final inspectedZip =
            await AssetPatchService.inspectZipArchive(zipFile.path);
        expect(inspectedZip.isAssetPatch, isTrue);

        final found = await AssetPatchService.findMatchingInstalledMods(
          inspection: inspectedZip,
          patchModName: 'Anime Style Skimpy Portraits Robin',
          modsDir: modsDir.path,
        );
        expect(found.length, 1);

        final replaced = await AssetPatchService.applyPatchToTargetMod(
          modsDir: modsDir.path,
          zipPath: zipFile.path,
          targetModFolder: found.first.modFolderName,
          mappings: found.first.mappings,
        );
        expect(replaced, 1);
        expect(await origRobin.readAsBytes(), [9, 8, 7, 6]);

        // 5. 全格式统一暂存目录模式（模拟 .rar / .7z 解包后 inspectStagingDir + applyPatchFromStagingDir）
        final staging =
            await AssetPatchService.extractArchiveToStagingDir(zipFile.path);
        try {
          final stagedInspect =
              await AssetPatchService.inspectStagingDir(staging);
          expect(stagedInspect.isAssetPatch, isTrue);
          await origRobin.writeAsBytes([1, 1, 1, 1]);
          final stagedFound = await AssetPatchService.findMatchingInstalledMods(
            inspection: stagedInspect,
            patchModName: 'Anime Style Skimpy Portraits Robin',
            modsDir: modsDir.path,
          );
          final stagedReplaced =
              await AssetPatchService.applyPatchFromStagingDir(
            modsDir: modsDir.path,
            stagingDir: staging,
            targetModFolder: stagedFound.first.modFolderName,
            mappings: stagedFound.first.mappings,
          );
          expect(stagedReplaced, 1);
          expect(await origRobin.readAsBytes(), [9, 8, 7, 6]);
        } finally {
          if (await staging.exists()) await staging.delete(recursive: true);
        }
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('ModLocalizationService 在线语言解析与本地汉化体检测试', () {
    test('能精准识别 N 网多语言标签、独立汉化包交叉匹配、本地缺汉化与无需汉化模组', () {
      // 1. N 网在线多语言解析：Lookup Anything 带 Chinese/English/Japanese -> 自带中文
      const lookup = NexusMod(
        modId: 541,
        name: 'Lookup Anything',
        summary: 'See live info',
        description: '',
        author: 'Pathoschild',
        version: '1.55.0',
        pictureUrl: '',
        endorsements: 10000,
        downloads: 500000,
        categoryName: 'User Interface',
        updatedAt: null,
        createdAt: null,
        tags: ['English', 'Chinese', 'Japanese', 'Korean', 'SMAPI'],
      );
      final lookupLang = ModLocalizationService.analyzeRemoteMod(lookup);
      expect(lookupLang.support, RemoteChineseSupport.builtInChinese);
      expect(lookupLang.supportedLanguagesZh, containsAll(['中文', '英语', '日语', '韩语']));

      // 2. SVE 无 Chinese 标签 -> 标为无内置中文，提醒查汉化
      const sve = NexusMod(
        modId: 3753,
        name: 'Stardew Valley Expanded',
        summary: 'Huge expansion',
        description: '',
        author: 'FlashShifter',
        version: '1.15.11',
        pictureUrl: '',
        endorsements: 90000,
        downloads: 3000000,
        categoryName: 'Expansions',
        updatedAt: null,
        createdAt: null,
        tags: ['English', 'Other languages', 'Content Patcher'],
      );
      final sveLang = ModLocalizationService.analyzeRemoteMod(sve);
      expect(sveLang.support, RemoteChineseSupport.missingChinese);

      // 3. 本地汉化全量体检：自带 zh.json / 已装配套 SVE-Chinese / 仅 default.json 缺汉化 / 纯外观无需汉化
      final audit = ModLocalizationService.auditInstalledMods(const [
        (
          key: 'LookupAnything',
          name: 'Lookup Anything',
          folderName: 'LookupAnything',
          nexusId: 541,
          enabled: true,
          uniqueId: 'Pathoschild.LookupAnything',
          probe: LocalModI18nProbe(
            hasI18nFolder: true,
            hasChineseI18n: true,
            i18nLanguages: ['default', 'zh', 'ja'],
            hasDll: true,
          ),
        ),
        (
          key: 'SVE',
          name: 'Stardew Valley Expanded',
          folderName: '[CP] Stardew Valley Expanded',
          nexusId: 3753,
          enabled: true,
          uniqueId: 'FlashShifter.StardewValleyExpandedCP',
          probe: LocalModI18nProbe(
            hasI18nFolder: true,
            hasChineseI18n: false,
            i18nLanguages: ['default'],
            hasContentJson: true,
            contentHasTextKeys: true,
          ),
        ),
        (
          key: 'SVE_ZH',
          name: 'Stardew Valley Expanded - Chinese',
          folderName: '[CP] Stardew Valley Expanded - Chinese',
          nexusId: 10342,
          enabled: true,
          uniqueId: 'Community.SVE.ZH',
          probe: LocalModI18nProbe(
            hasContentJson: true,
            contentHasChinese: true,
          ),
        ),
        (
          key: 'Ridgeside',
          name: 'Ridgeside Village',
          folderName: '[CP] Ridgeside Village',
          nexusId: 7286,
          enabled: true,
          uniqueId: 'Rafseazz.RSVCP',
          probe: LocalModI18nProbe(
            hasI18nFolder: true,
            hasChineseI18n: false,
            i18nLanguages: ['default'],
            hasContentJson: true,
            contentHasTextKeys: true,
          ),
        ),
        (
          key: 'PortraitPack',
          name: 'Anime Style Skimpy Portraits',
          folderName: '[CP] Anime Style Skimpy Portraits',
          nexusId: 35000,
          enabled: true,
          uniqueId: 'Author.AnimePortraits',
          probe: LocalModI18nProbe(
            hasContentJson: true,
            contentHasChinese: false,
            contentHasTextKeys: false,
          ),
        ),
      ]);

      expect(audit['LookupAnything']?.status, LocalChineseStatus.builtInChinese);
      expect(
        audit['SVE']?.status,
        LocalChineseStatus.installedTranslationPack,
      );
      expect(audit['SVE_ZH']?.status, LocalChineseStatus.isTranslationPackSelf);
      expect(audit['Ridgeside']?.status, LocalChineseStatus.missingChinese);
      expect(
        audit['PortraitPack']?.status,
        LocalChineseStatus.noTranslationNeeded,
      );

      // 4. 核心检索名清洗
      expect(
        NexusApiService.extractCoreNameForTranslationSearch(
          '[CP] Stardew Valley Expanded (1.6)',
        ),
        'Stardew Valley Expanded',
      );
    });
  });

  group('LocalModPatcherService 游戏内列表名汉化与 i18n 占位符保护测试', () {
    test('manifest.json 仅改顶层 Name、绝不动 UniqueID，且支持字节级备份与 100% 还原', () async {
      const sampleManifest = '''
{
  // 这是作者自带的注释，https://smapi.io 不应被误删
  "Name": "Better Ranching",
  "Author": "Urbanyeti",
  "Version": "1.9.0",
  "UniqueID": "Urbanyeti.BetterRanching",
  "EntryDll": "BetterRanching.dll",
  "UpdateKeys": [ "Nexus:859", ],
}
''';
      final localized = LocalModPatcherService.buildLocalizedManifestContent(
        rawManifestText: sampleManifest,
        zhDisplayName: '更好的牧场',
      );
      expect(localized, isNotNull);
      expect(localized, contains('"Name": "更好的牧场 (Better Ranching)"'));
      expect(localized, contains('"UniqueID": "Urbanyeti.BetterRanching"'));
      expect(localized, contains('"EntryDll": "BetterRanching.dll"'));

      // 防重复套娃：对已含中文的 manifest 不允许二次包裹
      final twice = LocalModPatcherService.buildLocalizedManifestContent(
        rawManifestText: localized!,
        zhDisplayName: '更好的牧场',
      );
      expect(twice, isNull);

      // 真实磁盘目录端到端写入 -> 自动备份 -> 无损还原验证
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_gmcm_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'BetterRanching'));
        await modDir.create(recursive: true);
        final manifestFile = File(p.join(modDir.path, 'manifest.json'));
        await manifestFile.writeAsString(sampleManifest);

        final ok = await LocalModPatcherService.localizeModDisplayName(
          modsDir: tmpDir.path,
          folderName: 'BetterRanching',
          manifestRelPath: 'manifest.json',
          zhDisplayName: '更好的牧场',
          useAndroidShizuku: false,
        );
        expect(ok, isTrue);
        expect(
          await File('${manifestFile.path}.stardewnw_orig').exists(),
          isTrue,
        );
        expect(
          await manifestFile.readAsString(),
          contains('更好的牧场 (Better Ranching)'),
        );

        final restored = await LocalModPatcherService.restoreModDisplayName(
          modsDir: tmpDir.path,
          folderName: 'BetterRanching',
          manifestRelPath: 'manifest.json',
          useAndroidShizuku: false,
        );
        expect(restored, isTrue);
        expect(await manifestFile.readAsString(), sampleManifest);
        expect(
          await File('${manifestFile.path}.stardewnw_orig').exists(),
          isFalse,
        );
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('SMAPI i18n 插值变量与对话控制符能 100% 保护并精准还原', () {
      const raw =
          'Hello {{playerName}}, you got {0} gold!#\$b#Welcome to %farm!\$h^Check https://smapi.io';
      final pRes = LocalModPatcherService.protectSmapiI18nTokens(raw);
      expect(pRes.masked, isNot(contains('{{playerName}}')));
      expect(pRes.masked, isNot(contains('{0}')));
      expect(pRes.masked, isNot(contains('#\$b#')));
      expect(pRes.masked, isNot(contains('%farm')));
      expect(pRes.masked, isNot(contains('\$h')));

      // 模拟机翻引擎把占位符两侧加空格或改小写的情况
      final fakeZh = pRes.masked
          .replaceFirst('Hello', '你好')
          .replaceFirst('you got', '你获得了')
          .replaceFirst('gold!', '金币！')
          .replaceFirst('Welcome to', '欢迎来到')
          .replaceFirst('Check', '查看')
          .replaceFirst('@@V0@@', ' @@ v0 @@ ');
      final restored =
          LocalModPatcherService.restoreSmapiI18nTokens(fakeZh, pRes.tokens);
      expect(restored, contains('{{playerName}}'));
      expect(restored, contains('{0}'));
      expect(restored, contains('#\$b#'));
      expect(restored, contains('%farm'));
      expect(restored, contains('\$h'));
      expect(restored, contains('^'));
      expect(restored, contains('https://smapi.io'));
    });

    test('覆盖式 default.json 中文识别、纯中文名汉化包 UniqueID 匹配与 zh.json 自动注入回归测试', () async {
      // 1. 真实磁盘测试：原 MOD 的 i18n/default.json 被社区汉化覆盖为中文 UTF-8 后立刻判为已汉化
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_cov_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'BetterRanching'));
        final i18nDir = Directory(p.join(modDir.path, 'i18n'));
        await i18nDir.create(recursive: true);
        await File(p.join(modDir.path, 'manifest.json')).writeAsString('''
{
  "Name": "Better Ranching",
  "UniqueID": "Urbanyeti.BetterRanching",
  "Version": "1.9.0"
}
''');
        await File(p.join(i18nDir.path, 'default.json')).writeAsString('''
{
  "config.enabled": "启用更好的牧场提示",
  "config.hearts": "显示动物好感度图标"
}
''');
        final probe = await ModLocalizationService.probeLocalDirectory(modDir);
        expect(probe.defaultI18nHasChinese, isTrue);

        final audit = ModLocalizationService.auditInstalledMods([
          (
            key: 'BetterRanching',
            name: 'Better Ranching',
            folderName: 'BetterRanching',
            nexusId: 859,
            enabled: true,
            uniqueId: 'Urbanyeti.BetterRanching',
            probe: probe,
          ),
        ]);
        expect(
          audit['BetterRanching']?.status,
          LocalChineseStatus.builtInChinese,
        );
        expect(
          audit['BetterRanching']?.detailHint,
          contains('已覆盖为中文'),
        );

        // 2. 纯中文名独立汉化包，哪怕毫无英文重合，靠 manifest.json Dependencies.UniqueID 也能精准匹配本体
        final depAudit = ModLocalizationService.auditInstalledMods(const [
          (
            key: 'TargetMod',
            name: 'East Scarp',
            folderName: '[CP] East Scarp',
            nexusId: 5787,
            enabled: true,
            uniqueId: 'LemurKat.EastScarpe.CP',
            probe: LocalModI18nProbe(
              hasI18nFolder: true,
              hasChineseI18n: false,
              i18nLanguages: ['default'],
            ),
          ),
          (
            key: 'CnPack',
            name: '东悬崖超绝精翻中文包',
            folderName: '东悬崖汉化',
            nexusId: 0,
            enabled: true,
            uniqueId: 'Player.CnPack',
            probe: LocalModI18nProbe(
              hasContentJson: true,
              contentHasChinese: true,
              dependencyUniqueIds: ['LemurKat.EastScarpe.CP'],
            ),
          ),
        ]);
        expect(
          depAudit['TargetMod']?.status,
          LocalChineseStatus.installedTranslationPack,
        );

        // 3. 纯 i18n/zh.json 补丁包（原 MOD 只有 default.json 还没有 zh.json）能自动推导写入 i18n/zh.json
        final zhPatch = AssetPatchService.inspectArchiveEntries(const [
          (path: 'i18n/zh.json', size: 512),
        ]);
        expect(zhPatch.isAssetPatch, isTrue);
        final ranked = AssetPatchService.rankCandidates(
          rawModMatches: [
            {
              'folderName': 'BetterRanching',
              'name': 'Better Ranching',
              'nexusId': 859,
              'enabled': true,
              'matchedPaths': ['i18n/default.json'],
            },
          ],
          patchEntries: zhPatch.patchEntries,
          patchModName: 'Better Ranching Chinese Translation',
        );
        expect(ranked.length, 1);
        expect(ranked.first.mappings.first.targetRelPath, 'i18n/zh.json');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('SystemProxyService Windows 系统代理格式解析测试', () {
    test('能正确解析带协议、无协议及分协议格式的 Windows ProxyServer 字符串', () {
      expect(
        SystemProxyService.parseWindowsProxyServer('http://127.0.0.1:65532'),
        '127.0.0.1:65532',
      );
      expect(
        SystemProxyService.parseWindowsProxyServer('127.0.0.1:7890'),
        '127.0.0.1:7890',
      );
      expect(
        SystemProxyService.parseWindowsProxyServer(
          'http=127.0.0.1:7890;https=127.0.0.1:7891;socks=127.0.0.1:7892',
        ),
        '127.0.0.1:7891',
      );
      expect(SystemProxyService.parseWindowsProxyServer(''), isNull);
    });

    test('Windows 原地升级脚本能安全转义含单引号/中文/空格的路径并通过 PowerShell 语法校验', () {
      final script = AppUpdateService.buildWindowsUpdaterScript(
        zipPath: r"C:\Users\zo'o\Downloads\StardewNW_Updates\StardewNW-Windows-x64.zip",
        appDir: r"C:\Users\zo'o\Desktop\星露谷 NW",
        exePath: r"C:\Users\zo'o\Desktop\星露谷 NW\stardew_nw.exe",
        currentPid: 12345,
      );
      // 确认所有单引号均已双写转义，不再出现裸露的 zo'o
      expect(script.contains(r"zo'o"), isFalse);
      expect(script.contains(r"zo''o"), isTrue);
      expect(script.contains(r'Wait-Process -Id $oldPid'), isTrue);

      if (Platform.isWindows) {
        final tmp = File(
          p.join(Directory.systemTemp.path, 'stardewnw_syntax_check.ps1'),
        );
        tmp.writeAsStringSync('\uFEFF$script');
        try {
          final res = Process.runSync(
            'powershell.exe',
            [
              '-NoProfile',
              '-Command',
              r"$e = $null; [System.Management.Automation.Language.Parser]::ParseFile($env:STNW_PS_CHECK_FILE, [ref]$null, [ref]$e) | Out-Null; if ($e.Count -gt 0) { $e | ForEach-Object { Write-Error $_.Message }; exit 1 }",
            ],
            environment: {'STNW_PS_CHECK_FILE': tmp.path},
          );
          expect(res.exitCode, 0, reason: res.stderr.toString());
        } finally {
          if (tmp.existsSync()) tmp.deleteSync();
        }
      }
    });
  });

  group('N 网点赞（Endorse）错误映射与账号分仓持久化测试', () {
    test('能将 N 网官方各类点赞限制准确映射为中文提示并生成双通道同源脚本', () {
      final notDownloaded = ModEndorseResult.fromRawError(
        'NOT_DOWNLOADED_MOD: You must download this mod before endorsing.',
        targetEndorse: true,
      );
      expect(notDownloaded.success, isFalse);
      expect(notDownloaded.errorCode, 'not_downloaded');
      expect(notDownloaded.message, contains('先下载过该 MOD'));

      final tooSoon = ModEndorseResult.fromRawError(
        'TOO_SOON_AFTER_DOWNLOAD: Please wait 15 minutes after downloading.',
        targetEndorse: true,
      );
      expect(tooSoon.errorCode, 'too_soon');
      expect(tooSoon.message, contains('15 分钟'));

      final ownMod = ModEndorseResult.fromRawError(
        'IS_OWN_MOD: You cannot endorse your own file.',
        targetEndorse: true,
      );
      expect(ownMod.errorCode, 'own_mod');

      final notLoggedIn = ModEndorseResult.fromRawError(
        'UNAUTHENTICATED (401)',
        targetEndorse: true,
      );
      expect(notLoggedIn.errorCode, 'not_logged_in');

      // 验证双端共享 JS 包含官方 v2 GraphQL Mutation 与传统同源兜底接口
      final jsEndorse = NexusWebViewPage.buildEndorseJsScript(
        reqId: 7,
        modId: 1915,
        modUid: '5595645526455',
        endorse: true,
        postMessageExpr: 'StardewBridge.postMessage(JSON.stringify(obj))',
      );
      expect(jsEndorse, contains('createModEndorsement'));
      expect(jsEndorse, contains('5595645526455'));
      expect(jsEndorse, contains('/Core/Libs/Common/Managers/Mods?Endorse'));
      expect(jsEndorse, contains('mod_id=1915&positive=1'));

      final jsAbstain = NexusWebViewPage.buildEndorseJsScript(
        reqId: 8,
        modId: 1915,
        modUid: '5595645526455',
        endorse: false,
        postMessageExpr: 'StardewBridge.postMessage(JSON.stringify(obj))',
      );
      expect(jsAbstain, contains('abstainFromModEndorsement'));
      expect(jsAbstain, contains('mod_id=1915&positive=0'));
    });

    test('SettingsService 点赞记录按 N 网账号分仓独立保存且互不污染', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = SettingsService();
      await svc.init();

      // 账号 A 点赞 MOD #1915
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: false,
          isWebLoggedIn: true,
          userId: 1001,
          username: 'FarmerA',
        ),
      );
      expect(svc.isEndorsed(1915), isFalse);
      await svc.setEndorsed(1915, true);
      expect(svc.isEndorsed(1915), isTrue);

      // 切换到账号 B：不会看到账号 A 的点赞状态
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: false,
          isWebLoggedIn: true,
          userId: 2002,
          username: 'FarmerB',
        ),
      );
      expect(svc.isEndorsed(1915), isFalse);

      // 切回账号 A：点赞记录自动恢复，且支持取消点赞
      await svc.updateUserProfile(
        const NexusUserProfile(
          isLoggedIn: false,
          isWebLoggedIn: true,
          userId: 1001,
          username: 'FarmerA',
        ),
      );
      expect(svc.isEndorsed(1915), isTrue);
      await svc.setEndorsed(1915, false);
      expect(svc.isEndorsed(1915), isFalse);
    });
  });

  group('字体跟随系统调节、同 UniqueID 覆盖汉化弹窗与深层中文探测回归测试', () {
    test('AppSettings 字体设置默认跟随系统，关闭后按自定义比例缩放并持久化', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = SettingsService();
      await svc.init();

      // 默认开启「跟随系统默认字体」
      expect(svc.settings.followSystemFont, isTrue);
      const sysScaler = TextScaler.linear(1.25);
      expect(svc.settings.resolveTextScaler(sysScaler), sysScaler);

      // 关闭跟随系统，改为 90% 紧凑字号
      await svc.updateSettings(
        svc.settings.copyWith(followSystemFont: false, fontScale: 0.90),
      );
      expect(
        svc.settings.resolveTextScaler(sysScaler),
        const TextScaler.linear(0.90),
      );

      // 重新初始化后仍记住用户的字体设置
      final svc2 = SettingsService();
      await svc2.init();
      expect(svc2.settings.followSystemFont, isFalse);
      expect(svc2.settings.fontScale, closeTo(0.90, 0.001));
    });

    test('带说明文档与多层外壳的补丁可正常弹窗识别，且同 UniqueID 覆盖包可精准合并进原目录', () async {
      // 1. 含中文安装说明.txt、预览图.jpg 与两层包装目录的纯补丁包能剥壳并正确识别为补丁
      final inspected = AssetPatchService.inspectArchiveEntries(const [
        (path: '安装说明必看.txt', size: 200),
        (path: '效果预览.jpg', size: 50000),
        (path: '中文汉化包/原MOD名/i18n/zh.json', size: 1024),
      ]);
      expect(inspected.isAssetPatch, isTrue);
      expect(inspected.patchEntries.length, 1);
      expect(inspected.patchEntries.first.normalizedRelPath, 'i18n/zh.json');

      // 2. 同 UniqueID 覆盖式汉化包（外层文件夹名与原 MOD 不同，带 manifest.json + i18n/zh.json）
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_overlay_');
      try {
        final modsDir = Directory(p.join(tmpDir.path, 'Mods'));
        final origDir = Directory(p.join(modsDir.path, '[CP] OriginalMod'));
        await Directory(p.join(origDir.path, 'i18n')).create(recursive: true);
        await File(p.join(origDir.path, 'manifest.json')).writeAsString(
          '{"Name":"Original Mod","UniqueID":"Author.OriginalMod","Version":"1.0.0"}',
        );
        await File(p.join(origDir.path, 'i18n', 'default.json')).writeAsString(
          '{"greeting":"Hello farmer!"}',
        );

        final stagingDir = Directory(p.join(tmpDir.path, 'staging'));
        final pkgDir = Directory(p.join(stagingDir.path, 'OriginalMod_CN_Patch'));
        await Directory(p.join(pkgDir.path, 'i18n')).create(recursive: true);
        await File(p.join(pkgDir.path, 'manifest.json')).writeAsString(
          '{"Name":"Original Mod","UniqueID":"Author.OriginalMod","Version":"1.0.0"}',
        );
        await File(p.join(pkgDir.path, 'i18n', 'zh.json')).writeAsString(
          '{"greeting":"你好农夫！欢迎来到星露谷！"}',
        );

        final pkgs = await AssetPatchService.inspectStagingModPackages(stagingDir);
        expect(pkgs.length, 1);
        expect(pkgs.first.uniqueId, 'Author.OriginalMod');
        expect(pkgs.first.hasChineseFiles, isTrue);

        final written = await AssetPatchService.mergeModPackageIntoExisting(
          modsDir: modsDir.path,
          stagingDir: stagingDir,
          pkg: pkgs.first,
          targetModFolder: '[CP] OriginalMod',
        );
        expect(written, 2);

        // 合并后探测原 MOD 目录：立刻变为自带中文，不再报缺汉化！
        final probeAfter = await ModLocalizationService.probeLocalDirectory(origDir);
        expect(probeAfter.hasChineseI18n, isTrue);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('大文件末尾中文双头抽样、HasMod 独立汉化包绑定与 en-US 源语言识别测试', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_i18n_deep_');
      try {
        // 1. 大 content.json：前 75KB 全是英文 ConfigSchema，末尾才有中文 -> 双头抽样必须准确检出中文
        final bigModDir = Directory(p.join(tmpDir.path, 'BigConfigMod'));
        await bigModDir.create(recursive: true);
        final filler = List.filled(2500, '"Opt": { "AllowValues": "true, false" },').join('\n');
        await File(p.join(bigModDir.path, 'content.json')).writeAsString(
          '{\n  "ConfigSchema": {\n$filler\n  },\n  "Changes": [{ "Entries": { "DisplayName": "星露谷梦幻农场扩展" } }]\n}',
        );
        final bigProbe = await ModLocalizationService.probeLocalDirectory(bigModDir);
        expect(bigProbe.contentHasChinese, isTrue);

        // 2. 纯中文独立汉化包未写 Dependencies，只在 content.json 写了 "HasMod": "Dev.TargetQuest"
        final cnHasModDir = Directory(p.join(tmpDir.path, '星露谷任务扩展汉化'));
        await cnHasModDir.create(recursive: true);
        await File(p.join(cnHasModDir.path, 'manifest.json')).writeAsString(
          '{"Name":"星露谷任务扩展汉化","UniqueID":"Trans.QuestCN","Version":"1.0.0","ContentPackFor":{"UniqueID":"Pathoschild.ContentPatcher"}}',
        );
        await File(p.join(cnHasModDir.path, 'content.json')).writeAsString(
          '{"Changes":[{"Action":"EditData","Target":"Strings/UI","When":{"HasMod":"Dev.TargetQuest"},"Entries":{"a":"任务列表中文版"}}]}',
        );
        final cnProbe = await ModLocalizationService.probeLocalDirectory(cnHasModDir);
        expect(cnProbe.dependencyUniqueIds, contains('Dev.TargetQuest'));

        final audit = ModLocalizationService.auditInstalledMods([
          (
            key: 'TargetQuest',
            name: 'Target Quest',
            folderName: 'TargetQuest',
            nexusId: 0,
            enabled: true,
            uniqueId: 'Dev.TargetQuest',
            probe: const LocalModI18nProbe(
              hasI18nFolder: true,
              hasChineseI18n: false,
              i18nLanguages: ['default'],
            ),
          ),
          (
            key: '星露谷任务扩展汉化',
            name: '星露谷任务扩展汉化',
            folderName: '星露谷任务扩展汉化',
            nexusId: 0,
            enabled: true,
            uniqueId: 'Trans.QuestCN',
            probe: cnProbe,
          ),
        ]);
        expect(
          audit['TargetQuest']?.status,
          LocalChineseStatus.installedTranslationPack,
        );

        // 3. i18n/en-US.json 也能被正确识别为可机翻源文件
        final enUsDir = Directory(p.join(tmpDir.path, 'EnUsMod'));
        await Directory(p.join(enUsDir.path, 'i18n')).create(recursive: true);
        await File(p.join(enUsDir.path, 'i18n', 'en-US.json')).writeAsString(
          '{"title":"Super Farm"}',
        );
        final enUsProbe = await ModLocalizationService.probeLocalDirectory(enUsDir);
        expect(enUsProbe.i18nDefaultRelPath, 'i18n/en-US.json');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('ModExportService 下载完成压缩包导出到本地测试', () {
    test('能通过文件头魔数识别无后缀 UUID 缓存包的真实格式，生成合法文件名并防覆盖', () async {
      // 1. 魔数识别 ZIP / RAR / 7Z（模拟 N 网新版 CDN 无后缀 UUID 文件）
      expect(
        ModExportService.detectArchiveExtension(
          [0x50, 0x4B, 0x03, 0x04, 0x14, 0x00],
          fallbackName: '49_65_88_4965883d-1234-5678',
        ),
        '.zip',
      );
      expect(
        ModExportService.detectArchiveExtension(
          [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00],
          fallbackName: 'no_ext_uuid_file',
        ),
        '.rar',
      );
      expect(
        ModExportService.detectArchiveExtension(
          [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04],
          fallbackName: 'no_ext_uuid_file',
        ),
        '.7z',
      );

      // 2. 合法可读导出文件名生成（剥离非法字符、不重复拼接、自动补全 #modId 与后缀）
      final built1 = ModExportService.buildExportFileName(
        modName: 'Lookup Anything: 1.6?',
        fileName: 'Lookup Anything 1.55.0.zip',
        modId: 541,
        extension: '.zip',
      );
      expect(built1.contains(':'), isFalse);
      expect(built1.contains('?'), isFalse);
      expect(built1, endsWith('(#541).zip'));

      final built2 = ModExportService.buildExportFileName(
        modName: 'Stardew Valley Expanded',
        fileName: 'Grandpa Farm',
        modId: 3753,
        extension: '.rar',
      );
      expect(built2, 'Stardew Valley Expanded - Grandpa Farm (#3753).rar');

      // 3. 真实临时目录魔数探测 + 重名防覆盖路径生成
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_export_');
      try {
        final rawUuidFile = File(p.join(tmpDir.path, 'abc_uuid_no_ext'));
        await rawUuidFile.writeAsBytes([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04]);
        final ext = await ModExportService.detectArchiveExtensionFromFile(
          rawUuidFile.path,
        );
        expect(ext, '.7z');

        final existing = File(p.join(tmpDir.path, 'SVE (#3753).zip'));
        await existing.writeAsBytes([1, 2, 3]);
        final uniquePath = ModExportService.resolveUniqueFilePath(
          tmpDir.path,
          'SVE (#3753).zip',
        );
        expect(p.basename(uniquePath), 'SVE (#3753) (1).zip');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('LocalModCatalogService 原 MOD 精准回源匹配与大厅同款分类测试', () {
    test('能还原列表已汉化括号（含嵌套括号）并正确提取子包搜索主干词', () {
      // 用户真实反馈场景：被方案 A 汉化包裹的子模块名
      expect(
        LocalModCatalogService.extractOriginalEnglishName(
          '青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)',
        ),
        'Childhood Sweetheart Caroline - Portrait',
      );
      // 嵌套括号不截断
      expect(
        LocalModCatalogService.extractOriginalEnglishName(
          '青梅竹马卡洛琳（大修） (Childhood Sweetheart Caroline (Overhaul))',
        ),
        'Childhood Sweetheart Caroline (Overhaul)',
      );

      final candidates = LocalModCatalogService.buildSearchCandidates(
        rawName: '青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)',
        folderName: '[CP] Childhood Sweetheart Caroline - Portrait',
      );
      expect(candidates, isNotEmpty);
      expect(candidates.first, 'Childhood Sweetheart Caroline');
    });

    test('无 nexusId 的子模块能通过同目录兄弟模组 / 下载历史零网络反查，且远程择优不误跳翻译包', () {
      const portraitSubMod = LocalModMeta(
        folderName: '[CP] Childhood Sweetheart Caroline - Portrait',
        name: '青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)',
        author: 'sorkrim AND Solariaze',
        description: 'CSC肖像',
        uniqueId: 'sorkrim.CSC.Portrait',
        nexusId: 0,
      );
      const mainOverhaulMod = LocalModMeta(
        folderName: '[CP] Childhood Sweetheart Caroline',
        name: '青梅竹马卡洛琳（大修） (Childhood Sweetheart Caroline (Overhaul))',
        author: 'sorkrim',
        description: 'Caroline overhaul',
        uniqueId: 'sorkrim.CSC',
        nexusId: 16220,
      );

      // 1. 兄弟模组零网络反查：瞬间命中主包 #16220
      final viaSibling = LocalModCatalogService.resolveLocalNexusId(
        target: portraitSubMod,
        allLocalMods: const [portraitSubMod, mainOverhaulMod],
      );
      expect(viaSibling, 16220);

      // 2. 无兄弟模组时通过本机下载记录反查命中 #16220
      final viaDownload = LocalModCatalogService.resolveLocalNexusId(
        target: portraitSubMod,
        allLocalMods: const [portraitSubMod],
        downloads: [
          DownloadedModRecord(
            modId: 16220,
            modName: 'Childhood Sweetheart Caroline (Overhaul)',
            fileName: 'Childhood Sweetheart Caroline 1.6.zip',
            localPath: '',
            downloadedAt: DateTime(2027, 1, 1),
            installed: true,
          ),
        ],
      );
      expect(viaDownload, 16220);

      // 3. 远程搜索结果打分：优先命中原作者主包 #16220，绝不误跳第三方外语翻译包 #29999
      final picked = LocalModCatalogService.pickBestRemoteMatch(
        target: portraitSubMod,
        candidates: const [
          NexusMod(
            modId: 29999,
            name: 'Childhood Sweetheart Caroline - Korean Translation',
            summary: 'Korean translation',
            description: '',
            author: 'SomeTranslator',
            version: '1.0',
            pictureUrl: '',
            endorsements: 120,
            downloads: 5000,
            categoryName: 'Characters',
            updatedAt: null,
            createdAt: null,
          ),
          NexusMod(
            modId: 16220,
            name: 'Childhood Sweetheart Caroline (Overhaul)',
            summary: 'Caroline dialogue and portrait overhaul',
            description: '',
            author: 'sorkrim',
            version: '1.6',
            pictureUrl: '',
            endorsements: 8000,
            downloads: 120000,
            categoryName: 'Characters',
            updatedAt: null,
            createdAt: null,
          ),
        ],
      );
      expect(picked?.modId, 16220);
    });

    test('本地模组大厅分类映射与持久化缓存完全对齐 MOD 广场 8 大类', () async {
      // 1. N 网官方分类映射
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Portraits'), 'characters');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Expansions'), 'expansions');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Visuals and Graphics'), 'visuals');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Gameplay Mechanics'), 'gameplay');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Crops'), 'farm');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Modding Tools'), 'tools');
      expect(LocalModCatalogService.mapRawNexusCategoryToGroupId('Miscellaneous'), 'misc');

      // 2. 离线启发式分类兜底（无官方缓存时立刻归入对应大类）
      expect(
        LocalModCatalogService.classifyCategoryGroupId(
          mod: const LocalModMeta(
            folderName: '[CP] Caroline Portrait',
            name: '青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)',
            author: 'sorkrim',
            description: 'CSC肖像',
            uniqueId: 'sorkrim.CSC.Portrait',
            nexusId: 0,
          ),
        ),
        'characters',
      );
      expect(
        LocalModCatalogService.classifyCategoryGroupId(
          mod: const LocalModMeta(
            folderName: 'ContentPatcher',
            name: 'Content Patcher',
            author: 'Pathoschild',
            description: 'Loads content packs',
            uniqueId: 'Pathoschild.ContentPatcher',
            nexusId: 1915,
            hasDll: true,
          ),
        ),
        'tools',
      );
      expect(
        LocalModCatalogService.classifyCategoryGroupId(
          mod: const LocalModMeta(
            folderName: 'Automate',
            name: 'Automate',
            author: 'Pathoschild',
            description: 'Automate machines',
            uniqueId: 'Pathoschild.Automate',
            nexusId: 1063,
            hasDll: true,
          ),
        ),
        'gameplay',
      );

      // 3. SettingsService 分类持久化缓存验证
      SharedPreferences.setMockInitialValues({});
      final svc = SettingsService();
      await svc.init();
      await svc.cacheModCategories({16220: 'Portraits', 3753: 'Expansions'});
      expect(svc.getCachedModCategory(16220), 'Portraits');
      expect(svc.getCachedModCategory(3753), 'Expansions');

      // 重新加载验证持久化落盘
      final svc2 = SettingsService();
      await svc2.init();
      expect(svc2.getCachedModCategory(16220), 'Portraits');
    });
  });

  group('LocalModHealthService 批量查 MOD 更新与缺失前置一键体检测试', () {
    test('语义化版本号对比精准兼容 v 前缀、缺段补零与预发布版本，绝不误报', () {
      expect(LocalModHealthService.isRemoteVersionNewer('2.9.1', '2.9.0'), isTrue);
      expect(LocalModHealthService.isRemoteVersionNewer('1.15.11', '1.15.9'), isTrue);
      expect(LocalModHealthService.isRemoteVersionNewer('1.6.0', '1.6.0-beta.2'), isTrue);
      expect(LocalModHealthService.isRemoteVersionNewer('1.6.0-beta.3', '1.6.0-beta.2'), isTrue);
      expect(LocalModHealthService.isRemoteVersionNewer('1.6.0', '1.6'), isFalse);
      expect(LocalModHealthService.isRemoteVersionNewer('v2.9.1', '2.9.1'), isFalse);
      expect(LocalModHealthService.isRemoteVersionNewer('2.8.0', '2.9.1'), isFalse);

      final updates = LocalModHealthService.computeAvailableUpdates(
        localMods: const [
          LocalModHealthInput(
            folderName: 'ContentPatcher',
            name: 'Content Patcher',
            version: '2.8.0',
            uniqueId: 'Pathoschild.ContentPatcher',
            effectiveNexusId: 1915,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'LookupAnything',
            name: 'Lookup Anything',
            version: '1.55.0',
            uniqueId: 'Pathoschild.LookupAnything',
            effectiveNexusId: 541,
            enabled: true,
          ),
        ],
        remoteBriefs: {
          1915: (
            modId: 1915,
            name: 'Content Patcher',
            version: '2.9.1',
            categoryName: 'Modding Tools',
            updatedAt: DateTime(2027, 1, 1),
          ),
          541: (
            modId: 541,
            name: 'Lookup Anything',
            version: '1.55.0',
            categoryName: 'User Interface',
            updatedAt: DateTime(2026, 12, 1),
          ),
        },
      );
      expect(updates.keys, ['ContentPatcher']);
      expect(updates['ContentPatcher']?.remoteVersion, '2.9.1');
    });

    test('缺失前置体检严格忽略 IsRequired:false 可选依赖，并区分未安装与本地已禁用前置', () async {
      // 1. 真实临时磁盘探测：ContentPackFor(必选) + SpaceCore(必选) + GMCM(IsRequired:false 可选)
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_deps_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'MyExpansion'));
        await modDir.create(recursive: true);
        await File(p.join(modDir.path, 'manifest.json')).writeAsString('''
{
  "Name": "My Expansion",
  "UniqueID": "Dev.MyExpansion",
  "Version": "1.0.0",
  "ContentPackFor": { "UniqueID": "Pathoschild.ContentPatcher" },
  "Dependencies": [
    { "UniqueID": "spacechase0.SpaceCore" },
    { "UniqueID": "spacechase0.GenericModConfigMenu", "IsRequired": false }
  ]
}
''');
        final probe = await ModLocalizationService.probeLocalDirectory(modDir);
        expect(
          probe.requiredDependencyUniqueIds,
          containsAll(['Pathoschild.ContentPatcher', 'spacechase0.SpaceCore']),
        );
        expect(
          probe.requiredDependencyUniqueIds,
          isNot(contains('spacechase0.GenericModConfigMenu')),
        );

        // 2. 体检验证：ContentPatcher 被禁用 -> disabledLocally；SpaceCore 未装 -> notInstalled (#1348)
        final audit = LocalModHealthService.auditMissingDependencies([
          LocalModHealthInput(
            folderName: 'MyExpansion',
            name: 'My Expansion',
            version: '1.0.0',
            uniqueId: 'Dev.MyExpansion',
            effectiveNexusId: 0,
            enabled: true,
            allUniqueIds: probe.allUniqueIds,
            requiredDependencyUniqueIds: probe.requiredDependencyUniqueIds,
          ),
          const LocalModHealthInput(
            folderName: '.ContentPatcher',
            name: 'Content Patcher',
            version: '2.9.1',
            uniqueId: 'Pathoschild.ContentPatcher',
            effectiveNexusId: 1915,
            enabled: false,
            allUniqueIds: ['Pathoschild.ContentPatcher'],
          ),
        ]);
        expect(audit.containsKey('MyExpansion'), isTrue);
        final issues = audit['MyExpansion']!.issues;
        expect(issues.length, 2);
        final cpIssue = issues.firstWhere(
          (i) => i.requiredUniqueId == 'Pathoschild.ContentPatcher',
        );
        expect(cpIssue.kind, MissingDepKind.disabledLocally);
        expect(cpIssue.disabledFolderName, '.ContentPatcher');

        final scIssue = issues.firstWhere(
          (i) => i.requiredUniqueId == 'spacechase0.SpaceCore',
        );
        expect(scIssue.kind, MissingDepKind.notInstalled);
        expect(scIssue.knownNexusId, 1348);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('SmapiLogAnalyzerService SMAPI 日志红字崩溃急救箱测试', () {
    test('能精准解析环境信息、Skipped mods 各类原因、聚合红字 ERROR 报错与可更新清单', () {
      const sampleLog = '''
[12:01:00 INFO  SMAPI] SMAPI 4.1.10 with Stardew Valley 1.6.15 on Microsoft Windows 11
[12:01:02 INFO  SMAPI] Loaded 42 mods:
[12:01:03 ERROR SMAPI] Skipped mods
[12:01:03 ERROR SMAPI] --------------------------------------------------
[12:01:03 ERROR SMAPI]    These mods could not be added to your game.
[12:01:03 ERROR SMAPI]    - Ridgeside Village 2.5.10 because it requires mods which aren't installed (spacechase0.SpaceCore).
[12:01:03 ERROR SMAPI]    - OldBrokenMod 1.0.0 because it's no longer compatible. Please check for a new version at https://smapi.io/mods
[12:01:03 ERROR SMAPI]    - RobinNoTattoo because it contains files, but none of them are manifest.json.
[12:01:03 ERROR SMAPI]    - Automate 2.0 because you have multiple copies of this mod installed.
[12:01:05 ALERT SMAPI] You can update 1 mods:
[12:01:05 ALERT SMAPI]    Content Patcher 2.9.1: https://www.nexusmods.com/stardewvalley/mods/1915 (you have 2.8.0)
[12:02:10 ERROR Content Patcher] Failed parsing content.json: JsonReaderException at line 12
[12:02:11 ERROR Content Patcher] Failed parsing content.json: JsonReaderException at line 12
[12:02:12 ERROR BadMod] Mod crashed on tick: System.NullReferenceException: Object reference not set
''';
      final report = SmapiLogAnalyzerService.analyzeLogText(
        sampleLog,
        installedMods: const [
          LocalModHealthInput(
            folderName: 'OldBrokenMod',
            name: 'OldBrokenMod',
            version: '1.0.0',
            uniqueId: 'Dev.OldBrokenMod',
            effectiveNexusId: 0,
            enabled: true,
          ),
        ],
      );

      expect(report.smapiVersion, '4.1.10');
      expect(report.gameVersion, '1.6.15');
      expect(report.loadedModsCount, 42);
      expect(report.isHealthy, isFalse);

      expect(
        report.issues.any(
          (i) =>
              i.type == SmapiLogIssueType.missingDependency &&
              i.missingDepIds.contains('spacechase0.SpaceCore'),
        ),
        isTrue,
      );
      final incompat = report.issues
          .firstWhere((i) => i.type == SmapiLogIssueType.incompatible);
      expect(incompat.matchedFolderName, 'OldBrokenMod');
      expect(incompat.matchedEnabled, isTrue);

      expect(
        report.issues.any((i) => i.type == SmapiLogIssueType.invalidStructure),
        isTrue,
      );
      expect(
        report.issues.any((i) => i.type == SmapiLogIssueType.duplicateMod),
        isTrue,
      );
      final cpErr = report.issues.firstWhere(
        (i) =>
            i.type == SmapiLogIssueType.runtimeError &&
            i.modName == 'Content Patcher',
      );
      expect(cpErr.occurrences, 2);
      expect(cpErr.zhTitle, contains('JSON'));

      expect(report.updateHints.length, 1);
      expect(report.updateHints.first.latestVersion, '2.9.1');
      expect(report.buildReadableSummary(), contains('SMAPI 日志诊断报告'));
    });
  });

  group('ModProfileService 模组方案预设与 ModShareListService 分享清单导出测试', () {
    test('能保存方案、精确计算切换差异并在真实目录批量启停，同时持久化至 SettingsService', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_prof_');
      try {
        await Directory(p.join(tmpDir.path, 'ContentPatcher')).create();
        await Directory(p.join(tmpDir.path, 'SVE')).create();
        await Directory(p.join(tmpDir.path, '.TractorMod')).create();

        const currentMods = [
          LocalModHealthInput(
            folderName: 'ContentPatcher',
            name: 'Content Patcher',
            version: '2.9.1',
            uniqueId: 'Pathoschild.ContentPatcher',
            effectiveNexusId: 1915,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'SVE',
            name: 'Stardew Valley Expanded',
            version: '1.15.11',
            uniqueId: 'FlashShifter.SVE',
            effectiveNexusId: 3753,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: '.TractorMod',
            name: 'Tractor Mod',
            version: '4.19.0',
            uniqueId: 'Pathoschild.TractorMod',
            effectiveNexusId: 1401,
            enabled: false,
          ),
        ];

        // 构造一个「联机轻量档」：只要 ContentPatcher + TractorMod，不要 SVE
        final coopProfile = ModProfilePreset(
          id: 'prof_coop',
          name: '好友联机轻量档',
          note: '关闭大型扩展',
          enabledUniqueIds: const [
            'pathoschild.contentpatcher',
            'pathoschild.tractormod',
          ],
          enabledFolderRoots: const ['contentpatcher', 'tractormod'],
          createdAt: DateTime(2027, 1, 2),
          updatedAt: DateTime(2027, 1, 2),
        );

        final diff = ModProfileService.computeSwitchDiff(
          profile: coopProfile,
          currentMods: currentMods,
        );
        expect(diff.isAlreadyMatching, isFalse);
        expect(diff.toEnableFolders, ['.TractorMod']);
        expect(diff.toDisableFolders, ['SVE']);

        final applied = await ModProfileService.applyProfileSwitch(
          diff: diff,
          modsDir: tmpDir.path,
          useAndroidShizuku: false,
        );
        expect(applied.succeeded, 2);
        expect(applied.failed, 0);
        expect(await Directory(p.join(tmpDir.path, 'TractorMod')).exists(), isTrue);
        expect(await Directory(p.join(tmpDir.path, '.SVE')).exists(), isTrue);

        // SettingsService 持久化读写验证
        SharedPreferences.setMockInitialValues({});
        final svc = SettingsService();
        await svc.init();
        await svc.saveModProfile(coopProfile);
        expect(svc.modProfiles.length, 1);

        final svc2 = SettingsService();
        await svc2.init();
        expect(svc2.modProfiles.length, 1);
        expect(svc2.modProfiles.first.name, '好友联机轻量档');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('一键导出 MOD 分享清单能按大厅分类分组并输出社区纯文本与 Markdown 格式', () {
      const items = [
        ShareModItem(
          rawName: 'Stardew Valley Expanded',
          zhName: '星露谷物语扩展',
          version: '1.15.11',
          author: 'FlashShifter',
          categoryGroupId: 'expansions',
          nexusId: 3753,
          enabled: true,
        ),
        ShareModItem(
          rawName: '青梅竹马卡洛琳 - 肖像 (Childhood Sweetheart Caroline - Portrait)',
          zhName: '青梅竹马卡洛琳 - 肖像',
          version: '1.0.0',
          author: 'sorkrim',
          categoryGroupId: 'characters',
          nexusId: 16220,
          enabled: true,
        ),
        ShareModItem(
          rawName: 'Disabled Mod',
          zhName: '已禁用的模组',
          version: '1.0',
          author: 'Test',
          categoryGroupId: 'misc',
          nexusId: 999,
          enabled: false,
        ),
      ];

      final community = ModShareListService.generateShareText(
        items: items,
        format: ModShareFormat.communityText,
        enabledOnly: true,
        generatedAt: DateTime(2027, 1, 2),
      );
      expect(community, contains('共 2 个已启用'));
      expect(community, contains('【扩展与剧情 · 1】'));
      expect(community, contains('星露谷物语扩展 (Stardew Valley Expanded) v1.15.11 [N网#3753]'));
      expect(community, contains('【人物与肖像 · 1】'));
      expect(community, isNot(contains('Disabled Mod')));

      final md = ModShareListService.generateShareText(
        items: items,
        format: ModShareFormat.markdown,
        enabledOnly: false,
        generatedAt: DateTime(2027, 1, 2),
      );
      expect(md, contains('共收录 **3** 个本地 MOD'));
      expect(
        md,
        contains('[Nexus #3753](https://www.nexusmods.com/stardewvalley/mods/3753)'),
      );
      expect(md, contains('`已禁用`'));
    });
  });

  group('ModConfigEditorService 集成式可视化模组配置中心测试', () {
    test('未进游戏仅有 Content Patcher ConfigSchema 也能可视化预设并自动生成合法 config.json', () async {
      expect(
        ModConfigEditorService.splitHumanKey('EnableWateringCan'),
        'Enable Watering Can',
      );
      expect(
        ModConfigEditorService.splitHumanKey('tractor_radius'),
        'tractor radius',
      );

      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_cfg_cp_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'CarolinePortrait'));
        await modDir.create(recursive: true);
        await File(p.join(modDir.path, 'manifest.json')).writeAsString(
          '{"Name":"Caroline Portrait","UniqueID":"Dev.CarolinePortrait","Version":"1.0.0"}',
        );
        await File(p.join(modDir.path, 'content.json')).writeAsString('''
{
  "Format": "2.0.0",
  "ConfigSchema": {
    "HairStyle": {
      "AllowValues": "Short, Long, Ponytail",
      "Default": "Long",
      "Section": "Appearance",
      "Description": "Choose Caroline hair style"
    },
    "EnableSwimsuit": {
      "AllowValues": "true, false",
      "Default": "false",
      "Section": "Appearance"
    },
    "ActiveSeasons": {
      "AllowValues": "Spring, Summer, Fall, Winter",
      "AllowMultiple": true,
      "Default": "Spring, Summer"
    }
  },
  "Changes": []
}
''');
        final probe = await ModLocalizationService.probeLocalDirectory(modDir);
        expect(probe.hasConfigSchema, isTrue);
        expect(probe.configRelPath, isEmpty);
        expect(probe.isConfigurable, isTrue);

        final doc = await ModConfigEditorService.loadModConfig(
          modsDir: tmpDir.path,
          folderName: 'CarolinePortrait',
          configRelPath: probe.configRelPath,
          contentJsonRelPath: probe.contentJsonRelPath,
          hasConfigBackup: probe.hasConfigBackup,
          useAndroidShizuku: false,
        );
        expect(doc.configFileExists, isFalse);
        expect(doc.hasSchema, isTrue);
        expect(doc.fields.length, 3);

        final hair = doc.fields.firstWhere((f) => f.keyName == 'HairStyle');
        expect(hair.type, ModConfigFieldType.singleChoice);
        expect(hair.allowedValues, ['Short', 'Long', 'Ponytail']);
        expect(hair.value, 'Long');
        hair.value = 'Ponytail';

        final swim = doc.fields.firstWhere((f) => f.keyName == 'EnableSwimsuit');
        expect(swim.type, ModConfigFieldType.boolean);
        expect(swim.value, isFalse);
        swim.value = true;

        final seasons =
            doc.fields.firstWhere((f) => f.keyName == 'ActiveSeasons');
        expect(seasons.type, ModConfigFieldType.multiChoice);
        seasons.value = ['Spring', 'Fall'];

        final ok = await ModConfigEditorService.saveModConfig(
          modsDir: tmpDir.path,
          doc: doc,
          useAndroidShizuku: false,
        );
        expect(ok, isTrue);

        final generated = File(p.join(modDir.path, 'config.json'));
        expect(await generated.exists(), isTrue);
        final text = await generated.readAsString();
        expect(text, contains('"HairStyle": "Ponytail"'));
        expect(text, contains('"EnableSwimsuit": "true"'));
        expect(text, contains('"ActiveSeasons": "Spring, Fall"'));
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('C# 模组嵌套 config.json 严格保留原生数字/布尔类型、自动备份并支持 100% 无损还原', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_cfg_cs_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'TractorMod'));
        await modDir.create(recursive: true);
        const origConfig = '''
{
  "Distance": 1,
  "TractorSpeed": -2.5,
  "HighlightRadius": true,
  "Controls": {
    "SummonTractor": "BackSpace"
  }
}
''';
        final cfgFile = File(p.join(modDir.path, 'config.json'));
        await cfgFile.writeAsString(origConfig);

        final probe = await ModLocalizationService.probeLocalDirectory(modDir);
        expect(probe.configRelPath, 'config.json');
        expect(probe.isConfigurable, isTrue);

        final doc = await ModConfigEditorService.loadModConfig(
          modsDir: tmpDir.path,
          folderName: 'TractorMod',
          configRelPath: probe.configRelPath,
          contentJsonRelPath: probe.contentJsonRelPath,
          hasConfigBackup: probe.hasConfigBackup,
          useAndroidShizuku: false,
        );
        expect(doc.configFileExists, isTrue);

        final dist = doc.fields.firstWhere((f) => f.keyName == 'Distance');
        expect(dist.type, ModConfigFieldType.integer);
        dist.value = 3;

        final speed = doc.fields.firstWhere((f) => f.keyName == 'TractorSpeed');
        expect(speed.type, ModConfigFieldType.decimal);
        speed.value = 1.5;

        final keyField =
            doc.fields.firstWhere((f) => f.keyName == 'SummonTractor');
        expect(keyField.section, 'Controls');
        keyField.value = 'F2';

        final saved = await ModConfigEditorService.saveModConfig(
          modsDir: tmpDir.path,
          doc: doc,
          useAndroidShizuku: false,
        );
        expect(saved, isTrue);

        // 校验首次自动备份已创建，且写回类型仍为原生 int/double/bool
        expect(await File('${cfgFile.path}.stardewnw_orig').exists(), isTrue);
        final writtenText = await cfgFile.readAsString();
        expect(writtenText, contains('"Distance": 3'));
        expect(writtenText, contains('"TractorSpeed": 1.5'));
        expect(writtenText, contains('"HighlightRadius": true'));
        expect(writtenText, contains('"SummonTractor": "F2"'));

        // 一键还原原版备份
        final restored = await ModConfigEditorService.restoreBackupConfig(
          modsDir: tmpDir.path,
          doc: doc,
          useAndroidShizuku: false,
        );
        expect(restored, isTrue);
        expect(await cfgFile.readAsString(), origConfig);
        expect(await File('${cfgFile.path}.stardewnw_orig').exists(), isFalse);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('内测排雷回归测试（防同系列误判汉化包与 isRequired 大小写误报缺前置）', () {
    test('同作者自带中文的 CP 兄弟模组绝不会被误判成另一模组的配套汉化包', () {
      final audit = ModLocalizationService.auditInstalledMods(const [
        (
          key: 'Kitchen',
          name: "(CR) Kisaa 的温馨乡村风厨房改造 ((CR) Kisaa's Cozy Rustic Kitchen)",
          folderName: '(CR) Kisaa Cozy Rustic Kitchen',
          nexusId: 30714,
          enabled: true,
          uniqueId: 'crystalinerose.Kitchen',
          probe: LocalModI18nProbe(
            hasContentJson: true,
            contentHasChinese: false,
            contentHasTextKeys: false,
            dependencyUniqueIds: ['Pathoschild.ContentPatcher'],
          ),
        ),
        (
          key: 'Greenhouse',
          name: "(CR) Kisaa 的温馨乡村风温室 ((CR) Kisaa's Cozy Rustic Greenhouse)",
          folderName: '(CR) Kisaa Cozy Rustic Greenhouse',
          nexusId: 30715,
          enabled: true,
          uniqueId: 'crystalinerose.Greenhouse',
          probe: LocalModI18nProbe(
            hasContentJson: true,
            contentHasChinese: true,
            dependencyUniqueIds: ['Pathoschild.ContentPatcher'],
          ),
        ),
      ]);
      expect(
        audit['Kitchen']?.status,
        isNot(LocalChineseStatus.installedTranslationPack),
      );
      expect(audit['Kitchen']?.matchedTranslationPackName, isNull);
    });

    test('manifest.json 中小写 isRequired:false、字符串 "false" 及 SMAPI 内置插件不误报缺前置', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_reqci_');
      try {
        final modDir = Directory(p.join(tmpDir.path, 'TestMod'));
        await modDir.create(recursive: true);
        await File(p.join(modDir.path, 'manifest.json')).writeAsString('''
{
  "Name": "Test Mod",
  "UniqueID": "Dev.TestMod",
  "Version": "1.0.0",
  "Dependencies": [
    { "uniqueId": "spacechase0.GenericModConfigMenu", "isRequired": false },
    { "UniqueID": "Pathoschild.Automate", "ISREQUIRED": "false" },
    { "UniqueID": "SMAPI.ConsoleCommands" }
  ]
}
''');
        final probe = await ModLocalizationService.probeLocalDirectory(modDir);
        expect(
          probe.requiredDependencyUniqueIds,
          isNot(contains('spacechase0.GenericModConfigMenu')),
        );
        expect(
          probe.requiredDependencyUniqueIds,
          isNot(contains('Pathoschild.Automate')),
        );

        final audit = LocalModHealthService.auditMissingDependencies([
          LocalModHealthInput(
            folderName: 'TestMod',
            name: 'Test Mod',
            version: '1.0.0',
            uniqueId: 'Dev.TestMod',
            effectiveNexusId: 0,
            enabled: true,
            allUniqueIds: probe.allUniqueIds,
            requiredDependencyUniqueIds: probe.requiredDependencyUniqueIds,
          ),
        ]);
        expect(audit, isEmpty);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('新版 N 网无扩展名 UUID ZIP 文件可按文件头魔数直走纯 Dart 解压而不触发 7z 误判', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_uuidzip_');
      try {
        final arch = Archive()
          ..addFile(
            ArchiveFile(
              'Parchment/manifest.json',
              42,
              '{"Name":"Parchment","UniqueID":"PE.Parch"}'.codeUnits,
            ),
          )
          ..addFile(
            ArchiveFile('Parchment/Parchment.dll', 4, [1, 2, 3, 4]),
          );
        // 故意模仿新版 N 网 CDN 无扩展名 UUID 缓存文件名
        final uuidFile = File(
          p.join(tmpDir.path, '6b_5c_35_6b5c353b-8a4b-454d-abbe-0252796b9e33'),
        );
        await uuidFile.writeAsBytes(ZipEncoder().encode(arch)!);

        final staging =
            await AssetPatchService.extractArchiveToStagingDir(uuidFile.path);
        try {
          expect(
            await File(p.join(staging.path, 'Parchment', 'manifest.json')).exists(),
            isTrue,
          );
          expect(
            await File(p.join(staging.path, 'Parchment', 'Parchment.dll')).exists(),
            isTrue,
          );
        } finally {
          if (await staging.exists()) await staging.delete(recursive: true);
        }
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('嵌套多子包 MOD 覆盖更新时能精准定位原组件子目录覆写 manifest.json 且保留用户 config.json', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_nestupd_');
      try {
        final modsDir = Directory(p.join(tmpDir.path, 'Mods'));
        final oldCpDir = Directory(p.join(modsDir.path, 'BigPack', '[CP] BigPack'));
        final oldFtmDir = Directory(p.join(modsDir.path, 'BigPack', '[FTM] BigPack'));
        await oldCpDir.create(recursive: true);
        await oldFtmDir.create(recursive: true);

        await File(p.join(oldCpDir.path, 'manifest.json')).writeAsString(
          '{"Name":"BigPack CP","UniqueID":"Dev.BigPack.CP","Version":"1.0.0"}',
        );
        await File(p.join(oldCpDir.path, 'config.json')).writeAsString(
          '{"MyCustomOption":true}',
        );
        await File(p.join(oldFtmDir.path, 'manifest.json')).writeAsString(
          '{"Name":"BigPack FTM","UniqueID":"Dev.BigPack.FTM","Version":"1.0.0"}',
        );

        // 1. 探测本地目录：每个子包的 UniqueID 均能精确定位到其子目录相对路径
        final probe = await ModLocalizationService.probeLocalDirectory(
          Directory(p.join(modsDir.path, 'BigPack')),
        );
        expect(probe.subdirForUniqueId('Dev.BigPack.CP'), '[CP] BigPack');
        expect(probe.subdirForUniqueId('Dev.BigPack.FTM'), '[FTM] BigPack');

        // 2. 模拟新版压缩包解压后的暂存目录（v1.2.0）
        final stagingDir = Directory(p.join(tmpDir.path, 'staging'));
        final newCpDir = Directory(p.join(stagingDir.path, 'BigPack_1.2.0', '[CP] BigPack'));
        final newFtmDir = Directory(p.join(stagingDir.path, 'BigPack_1.2.0', '[FTM] BigPack'));
        await newCpDir.create(recursive: true);
        await newFtmDir.create(recursive: true);
        await File(p.join(newCpDir.path, 'manifest.json')).writeAsString(
          '{"Name":"BigPack CP","UniqueID":"Dev.BigPack.CP","Version":"1.2.0"}',
        );
        await File(p.join(newFtmDir.path, 'manifest.json')).writeAsString(
          '{"Name":"BigPack FTM","UniqueID":"Dev.BigPack.FTM","Version":"1.2.0"}',
        );

        final pkgs = await AssetPatchService.inspectStagingModPackages(stagingDir);
        expect(pkgs.length, 2);

        for (final pkg in pkgs) {
          final subdir = probe.subdirForUniqueId(pkg.uniqueId);
          await AssetPatchService.mergeModPackageIntoExisting(
            modsDir: modsDir.path,
            stagingDir: stagingDir,
            pkg: pkg,
            targetModFolder: 'BigPack',
            targetSubdir: subdir,
          );
        }

        // 3. 验证顶层未被错层污染，两个子目录里的 manifest.json 均已升级为 1.2.0，且用户 config.json 完整保留
        expect(await File(p.join(modsDir.path, 'BigPack', 'manifest.json')).exists(), isFalse);
        expect(
          await File(p.join(oldCpDir.path, 'manifest.json')).readAsString(),
          contains('"1.2.0"'),
        );
        expect(
          await File(p.join(oldFtmDir.path, 'manifest.json')).readAsString(),
          contains('"1.2.0"'),
        );
        expect(
          await File(p.join(oldCpDir.path, 'config.json')).readAsString(),
          contains('"MyCustomOption":true'),
        );
        expect(LocalModHealthService.isRemoteVersionNewer('1.2.0', '1.2.0'), isFalse);
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('查 MOD 更新防误报：同页可选补丁(Mizu畜牧/卡洛琳肖像)、模糊猜ID、SMAPI权威判定与modFiles二次核验均不误报', () {
      // 1. 兼容 SMAPI 旧式对象格式 Version
      expect(
        LocalModHealthService.normalizeManifestVersion({
          'MajorVersion': 2,
          'MinorVersion': 5,
          'PatchVersion': 17,
        }),
        '2.5.17',
      );
      expect(
        LocalModHealthService.normalizeManifestVersion({
          'majorVersion': 1,
          'minorVersion': 6,
          'patchVersion': 0,
          'prereleaseTag': 'beta.2',
        }),
        '1.6.0-beta.2',
      );

      final inputs = [
        // 场景 A：Mizu 主包已是最新 1.0.6 + 同页 Animal Husbandry 可选补丁 1.0.1（即便写了同 Nexus ID 也绝不误报）
        const LocalModHealthInput(
          folderName: 'MizuCapybara',
          name: "Mizu's Capybara",
          version: '1.0.6',
          uniqueId: 'Mizu.Capybara',
          effectiveNexusId: 46817,
          manifestNexusId: 46817,
          enabled: true,
        ),
        const LocalModHealthInput(
          folderName: 'MizuCapybara_AH',
          name: "Mizu's Capybara - Animal Husbandry",
          version: '1.0.1',
          uniqueId: 'Mizu.Capybara.AH',
          effectiveNexusId: 46817,
          manifestNexusId: 46817,
          enabled: true,
        ),
        // 场景 B：无 UpdateKeys 的肖像子包（effectiveNexusId 是模糊猜的 16220，但 manifestNexusId 为 0）绝不盲目查更新
        const LocalModHealthInput(
          folderName: 'CarolinePortrait',
          name: 'Childhood Sweetheart Caroline - Portrait',
          version: '1.0.0',
          uniqueId: 'sorkrim.CSC.Portrait',
          effectiveNexusId: 16220,
          manifestNexusId: 0,
          enabled: true,
        ),
        // 场景 C：作者忘了改 manifest.json，但 SMAPI 官方权威返回无更新 -> 信任 SMAPI，不误报
        const LocalModHealthInput(
          folderName: 'AuthorForgotBump',
          name: 'Author Forgot Bump',
          version: '2.0.0',
          uniqueId: 'Dev.ForgotBump',
          effectiveNexusId: 99999,
          manifestNexusId: 99999,
          enabled: true,
        ),
        // 场景 D：网页标称版本写高了（2.1.0），但真实 MAIN 文件还是 2.0.0 -> modFiles 二次核验淘汰
        const LocalModHealthInput(
          folderName: 'WrongPageVer',
          name: 'Wrong Page Ver',
          version: '2.0.0',
          uniqueId: 'Dev.WrongPageVer',
          effectiveNexusId: 88888,
          manifestNexusId: 88888,
          enabled: true,
        ),
        // 场景 E：真正存在新版更新（1.0.2 -> 1.0.3）-> 精准检出
        const LocalModHealthInput(
          folderName: 'AlmanacEvent',
          name: 'Almanac Series - Event',
          version: '1.0.2',
          uniqueId: 'Dev.AlmanacEvent',
          effectiveNexusId: 58099,
          manifestNexusId: 58099,
          enabled: true,
        ),
      ];

      final briefs = <int,
          ({
            int modId,
            String name,
            String version,
            String categoryName,
            DateTime? updatedAt,
          })>{
        46817: (
          modId: 46817,
          name: "Mizu's Capybara",
          version: '1.0.6',
          categoryName: 'Livestock and Animals',
          updatedAt: DateTime(2026, 9, 9),
        ),
        16220: (
          modId: 16220,
          name: 'Childhood Sweetheart Caroline (Overhaul)',
          version: '2.2.6',
          categoryName: 'Characters',
          updatedAt: DateTime(2026, 11, 23),
        ),
        99999: (
          modId: 99999,
          name: 'Author Forgot Bump',
          version: '2.0.1',
          categoryName: 'Gameplay Mechanics',
          updatedAt: DateTime(2026, 8, 1),
        ),
        88888: (
          modId: 88888,
          name: 'Wrong Page Ver',
          version: '2.1.0',
          categoryName: 'Gameplay Mechanics',
          updatedAt: DateTime(2026, 8, 1),
        ),
        58099: (
          modId: 58099,
          name: 'Almanac Series - Event',
          version: '1.0.3',
          categoryName: 'User Interface',
          updatedAt: DateTime(2027, 1, 1),
        ),
      };

      final smapiOfficial = <String, SmapiOfficialUpdateResult>{
        'dev.forgotbump': const SmapiOfficialUpdateResult(
          uniqueId: 'Dev.ForgotBump',
          authoritative: true,
          suggestedVersion: null,
        ),
      };

      final cands = LocalModHealthService.computeAvailableUpdates(
        localMods: inputs,
        remoteBriefs: briefs,
        smapiOfficialResults: smapiOfficial,
      );
      expect(cands.containsKey('MizuCapybara_AH'), isFalse);
      expect(cands.containsKey('CarolinePortrait'), isFalse);
      expect(cands.containsKey('AuthorForgotBump'), isFalse);
      expect(cands.containsKey('WrongPageVer'), isTrue);
      expect(cands.containsKey('AlmanacEvent'), isTrue);

      final verified = LocalModHealthService.verifyUpdatesAgainstModFiles(
        candidates: cands,
        modsByFolder: {for (final e in inputs) e.folderName: e},
        modFilesByNexusId: {
          88888: const [
            ModFile(
              fileId: 1,
              name: 'Wrong Page Ver Main',
              version: '2.0.0',
              category: 'MAIN',
              sizeInBytes: 1000,
              uploadedTimestamp: 1700000000,
              description: '',
              isPrimary: true,
              uri: 'main.zip',
            ),
          ],
          58099: const [
            ModFile(
              fileId: 2,
              name: 'Almanac Event 1.0.3',
              version: '1.0.3',
              category: 'MAIN',
              sizeInBytes: 1000,
              uploadedTimestamp: 1798761600,
              description: '',
              isPrimary: true,
              uri: 'almanac.zip',
            ),
          ],
        },
      );
      expect(verified.keys.toList(), ['AlmanacEvent']);
      expect(verified['AlmanacEvent']?.remoteVersion, '1.0.3');
    });

    test('覆盖式旧版汉化包合并入新版主 MOD 时，preserveManifest=true 保留主 MOD 新版本号不倒退', () async {
      final tmpDir = await Directory.systemTemp.createTemp('stardewnw_zhver_');
      try {
        final modsDir = Directory(p.join(tmpDir.path, 'Mods'));
        final mainDir = Directory(p.join(modsDir.path, 'RobinMod'));
        await mainDir.create(recursive: true);
        await File(p.join(mainDir.path, 'manifest.json')).writeAsString(
          '{"Name":"Robin","UniqueID":"Dev.Robin","Version":"2.3.0"}',
        );

        final staging = Directory(p.join(tmpDir.path, 'staging'));
        final zhDir = Directory(p.join(staging.path, 'RobinMod_ZH'));
        await Directory(p.join(zhDir.path, 'i18n')).create(recursive: true);
        await File(p.join(zhDir.path, 'manifest.json')).writeAsString(
          '{"Name":"Robin","UniqueID":"Dev.Robin","Version":"2.0.0"}',
        );
        await File(p.join(zhDir.path, 'i18n', 'zh.json')).writeAsString('{"hi":"你好"}');

        final pkgs = await AssetPatchService.inspectStagingModPackages(staging);
        expect(pkgs.length, 1);
        await AssetPatchService.mergeModPackageIntoExisting(
          modsDir: modsDir.path,
          stagingDir: staging,
          pkg: pkgs.first,
          targetModFolder: 'RobinMod',
          preserveManifest: true,
        );
        // 汉化已成功写入，且主 MOD 的 manifest.json 版本号保持 2.3.0 未被旧版汉化包倒退为 2.0.0
        expect(await File(p.join(mainDir.path, 'i18n', 'zh.json')).exists(), isTrue);
        expect(
          await File(p.join(mainDir.path, 'manifest.json')).readAsString(),
          contains('"2.3.0"'),
        );
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('红字崩溃急救箱对照当前硬盘模组自动核销已卸载/已禁用/前置已补齐的历史报错与过期更新提示', () {
      const sampleLog = '''
[12:01:00 INFO  SMAPI] SMAPI 4.1.10 with Stardew Valley 1.6.15 on Android
[12:01:02 INFO  SMAPI] Loaded 3 mods:
[12:01:03 ERROR SMAPI] Skipped mods
[12:01:03 ERROR SMAPI] --------------------------------------------------
[12:01:03 ERROR SMAPI]    These mods could not be added to your game.
[12:01:03 ERROR SMAPI]    - DeletedMod 1.0.0 because it's no longer compatible.
[12:01:03 ERROR SMAPI]    - DisabledMod 1.0.0 because it's no longer compatible.
[12:01:03 ERROR SMAPI]    - FixedDepMod 1.0.0 because it requires mods which aren't installed (spacechase0.SpaceCore).
[12:01:03 ERROR SMAPI]    - StillBrokenMod 1.0.0 because it's no longer compatible.
[12:01:05 ALERT SMAPI] You can update 2 mods:
[12:01:05 ALERT SMAPI]    DeletedMod 1.2.0: https://www.nexusmods.com/stardewvalley/mods/111 (you have 1.0.0)
[12:01:05 ALERT SMAPI]    UpgradedMod 2.0.0: https://www.nexusmods.com/stardewvalley/mods/222 (you have 1.5.0)
[12:02:10 ERROR DeletedMod] Mod crashed on tick: System.NullReferenceException
''';
      final report = SmapiLogAnalyzerService.analyzeLogText(
        sampleLog,
        hasLocalModsSnapshot: true,
        installedMods: const [
          LocalModHealthInput(
            folderName: '.DisabledMod',
            name: 'DisabledMod',
            version: '1.0.0',
            uniqueId: 'Dev.DisabledMod',
            effectiveNexusId: 0,
            enabled: false,
          ),
          LocalModHealthInput(
            folderName: 'FixedDepMod',
            name: 'FixedDepMod',
            version: '1.0.0',
            uniqueId: 'Dev.FixedDepMod',
            effectiveNexusId: 0,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'SpaceCore',
            name: 'SpaceCore',
            version: '1.27.0',
            uniqueId: 'spacechase0.SpaceCore',
            effectiveNexusId: 1348,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'StillBrokenMod',
            name: 'StillBrokenMod',
            version: '1.0.0',
            uniqueId: 'Dev.StillBrokenMod',
            effectiveNexusId: 0,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'UpgradedMod',
            name: 'UpgradedMod',
            version: '2.0.0',
            uniqueId: 'Dev.UpgradedMod',
            effectiveNexusId: 222,
            enabled: true,
          ),
        ],
      );

      // 仅 StillBrokenMod 仍留在活跃异常区，DeletedMod(2条)/DisabledMod/FixedDepMod 全部自动归档至 resolvedIssues
      expect(report.issues.length, 1);
      expect(report.issues.first.modName, 'StillBrokenMod');
      expect(report.resolvedIssues.length, 4);
      expect(
        report.resolvedIssues.where((r) => r.resolvedReason == '该模组已从本机卸载').length,
        2,
      );
      expect(
        report.resolvedIssues.any((r) => r.resolvedReason == '该模组目前已禁用'),
        isTrue,
      );
      expect(
        report.resolvedIssues.any((r) => r.resolvedReason == '所需前置已补装并启用'),
        isTrue,
      );
      // 日志里的可更新提示也自动剔除了已卸载的 DeletedMod 与已升到 2.0.0 的 UpgradedMod
      expect(report.updateHints, isEmpty);
      expect(report.filteredOutUpdateHintsCount, 2);
    });

    test('卸载或清空本地模组后，SettingsService 同步复位下载管理的已安装标记', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = SettingsService();
      await svc.init();
      await svc.addDownloadRecord(
        DownloadedModRecord(
          modId: 1915,
          modName: 'Content Patcher',
          fileName: 'ContentPatcher-2.9.1.zip',
          localPath: '/tmp/cp.zip',
          downloadedAt: DateTime(2027, 1, 2),
          installed: true,
        ),
      );
      await svc.addDownloadRecord(
        DownloadedModRecord(
          modId: 1348,
          modName: 'SpaceCore',
          fileName: 'SpaceCore-1.27.zip',
          localPath: '/tmp/sc.zip',
          downloadedAt: DateTime(2027, 1, 2),
          installed: true,
        ),
      );

      await svc.markUninstalledForMod(
        nexusId: 1915,
        modName: 'Content Patcher',
        folderName: 'ContentPatcher',
      );
      expect(svc.downloads.firstWhere((d) => d.modId == 1915).installed, isFalse);
      expect(svc.downloads.firstWhere((d) => d.modId == 1348).installed, isTrue);

      await svc.markAllUninstalled();
      expect(svc.downloads.every((d) => !d.installed), isTrue);
    });

    test('红字急救箱绝不把 Skipped mods 紧随其后的 INFO Patched game code / Changed save serializer 正常模组误判为红字', () {
      const realSmapiLog = '''
[16:10:00 INFO  SMAPI] SMAPI 4.1.10 with Stardew Valley 1.6.15 on Android
[16:10:02 INFO  SMAPI] Loaded 100 mods:
[16:10:03 ERROR SMAPI] Skipped mods
[16:10:03 ERROR SMAPI] --------------------------------------------------
[16:10:03 ERROR SMAPI]    These mods could not be added to your game.

[16:10:03 ERROR SMAPI]    - RealBrokenMod 1.0.0 because it's no longer compatible.
[16:10:03 ERROR SMAPI]       Please check for a new version at https://smapi.io/mods

[16:10:03 INFO  SMAPI] Patched game code
[16:10:03 INFO  SMAPI] --------------------------------------------------
[16:10:03 INFO  SMAPI]    These mods directly change the game code. They're more likely to cause errors or bugs in-game; if
[16:10:03 INFO  SMAPI]    your game has issues, try removing these first. Otherwise you can ignore this message.

[16:10:03 INFO  SMAPI]    - Automate
[16:10:03 INFO  SMAPI]    - Content Patcher
[16:10:03 INFO  SMAPI]    - Extra Machine Config
[16:10:03 INFO  SMAPI]    - Generic Mod Config Menu
[16:10:03 INFO  SMAPI]    - SpaceCore

[16:10:03 INFO  SMAPI] Changed save serializer
[16:10:03 INFO  SMAPI] --------------------------------------------------
[16:10:03 INFO  SMAPI]    These mods change the save serializer.
[16:10:03 INFO  SMAPI]    - SpaceCore
[16:10:03 INFO  SMAPI]    - Custom Companions

[16:10:04 TRACE SMAPI] Loaded 85 content packs:
[16:10:04 TRACE SMAPI]    - SVE 1.15.11 by FlashShifter | for Content Patcher
[16:10:04 TRACE SMAPI]    - Mizu's Capybara 1.0.6 by Mizu | for Content Patcher
''';
      final report = SmapiLogAnalyzerService.analyzeLogText(realSmapiLog);
      // 必须精准只报出真正的 1 条 RealBrokenMod，绝不能把后面 Patched game code / Changed save serializer / Loaded content packs 里几十个正常模组当成红字！
      expect(report.issues.length, 1);
      expect(report.issues.first.modName, 'RealBrokenMod');
      expect(report.issues.first.type, SmapiLogIssueType.incompatible);
    });

    test('AssetPatchService 能精准识别 Portraiture 纯 PNG 高清肖像包与 .xnb 原版包并生成 Portraits 子目录映射', () {
      final portraitInspect = AssetPatchService.inspectArchiveEntries(const [
        (path: "LT's portrait/Abigail.png", size: 20480),
        (path: "LT's portrait/Haley.png", size: 20480),
        (path: "LT's portrait/Robin.png", size: 20480),
        (path: "LT's portrait/Sebastian_Winter.png", size: 20480),
      ]);
      expect(portraitInspect.isAssetPatch, isTrue);
      expect(portraitInspect.isPortraiturePack, isTrue);
      expect(portraitInspect.isXnbGameContentPatch, isFalse);

      final mappings = AssetPatchService.buildPortraitureInstallMappings(
        inspection: portraitInspect,
        packFolderName: "LT's portrait",
      );
      expect(mappings.length, 4);
      expect(mappings.first.targetRelPath, "Portraits/LT's portrait/Abigail.png");

      final xnbInspect = AssetPatchService.inspectArchiveEntries(const [
        (path: 'Portraits/Robin.xnb', size: 12000),
        (path: 'Characters/Robin.xnb', size: 12000),
      ]);
      expect(xnbInspect.isAssetPatch, isTrue);
      expect(xnbInspect.isPortraiturePack, isFalse);
      expect(xnbInspect.isXnbGameContentPatch, isTrue);
    });

    test('红字急救箱能按模组显示名核销已装前置，同时识别“已装但前置自身加载失败”与 couldn\'t be loaded 连带跳过', () {
      const sampleLog = '''
[17:00:00 INFO  SMAPI] SMAPI 4.1.10 with Stardew Valley 1.6.15 on Android
[17:00:01 INFO  SMAPI] Loaded 10 mods:
[17:00:02 ERROR SMAPI] Skipped mods
[17:00:02 ERROR SMAPI] --------------------------------------------------
[17:00:02 ERROR SMAPI]    These mods could not be added to your game.
[17:00:02 ERROR SMAPI]    - FixedContentPack 1.0.0 because it needs the 'Content Patcher' mod, which isn't installed.
[17:00:02 ERROR SMAPI]    - BrokenCore 1.0.0 because its DLL couldn't be loaded.
[17:00:02 ERROR SMAPI]    - VictimPack 1.0.0 because it requires mods which couldn't be loaded (Dev.BrokenCore).
''';
      final report = SmapiLogAnalyzerService.analyzeLogText(
        sampleLog,
        hasLocalModsSnapshot: true,
        installedMods: const [
          LocalModHealthInput(
            folderName: 'ContentPatcher',
            name: 'Content Patcher',
            version: '2.9.1',
            uniqueId: 'Pathoschild.ContentPatcher',
            effectiveNexusId: 1915,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'FixedContentPack',
            name: 'FixedContentPack',
            version: '1.0.0',
            uniqueId: 'Dev.FixedContentPack',
            effectiveNexusId: 0,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'BrokenCore',
            name: 'BrokenCore',
            version: '1.0.0',
            uniqueId: 'Dev.BrokenCore',
            effectiveNexusId: 0,
            enabled: true,
          ),
          LocalModHealthInput(
            folderName: 'VictimPack',
            name: 'VictimPack',
            version: '1.0.0',
            uniqueId: 'Dev.VictimPack',
            effectiveNexusId: 0,
            enabled: true,
          ),
        ],
      );

      // FixedContentPack 缺的 'Content Patcher'（模组显示名）已在本地装好且未加载失败 -> 自动核销
      expect(
        report.resolvedIssues.any((r) => r.modName == 'FixedContentPack'),
        isTrue,
      );
      // BrokenCore (DLL 不兼容) 与 VictimPack (因前置 BrokenCore 失败被连带跳过) 仍保留在活跃区且给出清晰中文原因
      expect(report.issues.length, 2);
      final dllIssue = report.issues.firstWhere((i) => i.modName == 'BrokenCore');
      expect(dllIssue.zhTitle, contains('.dll'));
      final victimIssue = report.issues.firstWhere((i) => i.modName == 'VictimPack');
      expect(victimIssue.zhTitle, contains('加载失败'));
    });

    test('防呆校验：AppUpdateService.currentVersion 必须与 pubspec.yaml 的版本号完全一致', () {
      final pubspecFile = File('pubspec.yaml');
      expect(pubspecFile.existsSync(), isTrue);
      final raw = pubspecFile.readAsStringSync();
      final m = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
          .firstMatch(raw);
      expect(m, isNotNull);
      expect(
        AppUpdateService.currentVersion,
        m!.group(1),
        reason: '发版时必须同步更新 AppUpdateService.currentVersion 与 pubspec.yaml！',
      );
    });
  });
}
