import 'package:flutter_test/flutter_test.dart';
import 'package:stardew_nw/models/mod_models.dart';
import 'package:stardew_nw/services/app_update_service.dart';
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
      expect(blocks.any((b) => b.type == BbcodeBlockType.spoiler && b.title == 'Changelog'), isTrue);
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
      expect(AppUpdateService.isVersionNewer('1.5.0', '1.4.1'), isTrue);
      expect(AppUpdateService.isVersionNewer('1.5.1', '1.5.0'), isTrue);
      expect(AppUpdateService.isVersionNewer('2.0.0', '1.9.9'), isTrue);
      expect(AppUpdateService.isVersionNewer('1.5.0', '1.5.0'), isFalse);
      expect(AppUpdateService.isVersionNewer('1.4.9', '1.5.0'), isFalse);
    });
  });
}
