/// BBCode 结构化区块类型
enum BbcodeBlockType {
  /// 章节小标题
  heading,

  /// 可点击展开/收起的折叠面板（对应 N 网 [spoiler]）
  spoiler,

  /// 代码块或配置项（原样等宽展示，不参与机翻，避免 true/false 变“真/假”）
  code,

  /// 要点列表
  bulletList,

  /// 普通正文段落
  paragraph,
}

/// 单个结构化文档区块
class BbcodeBlock {
  const BbcodeBlock({
    required this.type,
    required this.content,
    this.title,
    this.items = const [],
  });

  final BbcodeBlockType type;
  final String content;
  final String? title;
  final List<String> items;
}

/// Nexus Mods BBCode 结构化解析与清洗工具
class BbcodeParser {
  /// 提取 BBCode 中的所有图片 URL（最多返回前 [maxCount] 张）
  static List<String> extractImages(String bbcode, {int maxCount = 6}) {
    final regex =
        RegExp(r'\[img\](https?://[^\s\[]+)\[/img\]', caseSensitive: false);
    final urls = <String>[];
    for (final match in regex.allMatches(bbcode)) {
      final url = match.group(1)?.trim();
      if (url != null && url.isNotEmpty && !urls.contains(url)) {
        urls.add(url);
        if (urls.length >= maxCount) break;
      }
    }
    return urls;
  }

  /// 将原始 BBCode 解析为带层次结构（标题 / 折叠面板 / 代码块 / 列表 / 段落）的区块列表
  static List<BbcodeBlock> parseToBlocks(String raw) {
    if (raw.trim().isEmpty) return const [];
    final normalized = raw
        .replaceAll('<br />', '\n')
        .replaceAll('<br/>', '\n')
        .replaceAll('<br>', '\n')
        .replaceAll('\r\n', '\n');

    final blocks = <BbcodeBlock>[];
    // 先把 [spoiler]...[/spoiler] 与 [code]...[/code] 按顺序切分出来，保留真实结构
    final tokenRegex = RegExp(
      r'(\[spoiler(?:=[^\]]*)?\][\s\S]*?\[/spoiler\]|\[code\][\s\S]*?\[/code\])',
      caseSensitive: false,
    );

    int lastEnd = 0;
    for (final m in tokenRegex.allMatches(normalized)) {
      if (m.start > lastEnd) {
        _parseNormalSegment(normalized.substring(lastEnd, m.start), blocks);
      }
      final seg = m.group(0)!;
      final lower = seg.toLowerCase();
      if (lower.startsWith('[spoiler')) {
        final headerMatch =
            RegExp(r'^\[spoiler(?:=([^\]]*))?\]', caseSensitive: false)
                .firstMatch(seg);
        final title = headerMatch?.group(1)?.trim();
        final inner = seg
            .replaceFirst(
              RegExp(r'^\[spoiler(?:=[^\]]*)?\]', caseSensitive: false),
              '',
            )
            .replaceFirst(RegExp(r'\[/spoiler\]$', caseSensitive: false), '');
        final cleanedInner = toReadableText(inner);
        if (cleanedInner.isNotEmpty) {
          blocks.add(
            BbcodeBlock(
              type: BbcodeBlockType.spoiler,
              title: (title != null && title.isNotEmpty) ? title : '折叠内容（点击展开）',
              content: cleanedInner,
            ),
          );
        }
      } else if (lower.startsWith('[code]')) {
        final inner = seg
            .replaceFirst(RegExp(r'^\[code\]', caseSensitive: false), '')
            .replaceFirst(RegExp(r'\[/code\]$', caseSensitive: false), '')
            .trim();
        if (inner.isNotEmpty) {
          blocks.add(BbcodeBlock(type: BbcodeBlockType.code, content: inner));
        }
      }
      lastEnd = m.end;
    }

    if (lastEnd < normalized.length) {
      _parseNormalSegment(normalized.substring(lastEnd), blocks);
    }
    return blocks;
  }

  /// 解析普通文本段：自动识别章节标题、要点列表、配置代码行与普通段落
  static void _parseNormalSegment(String segment, List<BbcodeBlock> out) {
    final lines = segment.split('\n');
    final currentBullets = <String>[];
    final currentPara = <String>[];
    final currentCode = <String>[];

    void flushBullets() {
      if (currentBullets.isNotEmpty) {
        out.add(
          BbcodeBlock(
            type: BbcodeBlockType.bulletList,
            content: currentBullets.join('\n'),
            items: List<String>.from(currentBullets),
          ),
        );
        currentBullets.clear();
      }
    }

    void flushPara() {
      if (currentPara.isNotEmpty) {
        out.add(
          BbcodeBlock(
            type: BbcodeBlockType.paragraph,
            content: currentPara.join('\n'),
          ),
        );
        currentPara.clear();
      }
    }

    void flushCode() {
      if (currentCode.isNotEmpty) {
        out.add(
          BbcodeBlock(
            type: BbcodeBlockType.code,
            content: currentCode.join('\n'),
          ),
        );
        currentCode.clear();
      }
    }

    for (final rawLine in lines) {
      final trimmedRaw = rawLine.trim();
      if (trimmedRaw.isEmpty) {
        flushBullets();
        flushPara();
        flushCode();
        continue;
      }

      // 判断是否为明显的章节标题（[size=4/5/6] 或整行加粗短句）
      final isSizeHeading =
          RegExp(r'\[size=[4-7]\]', caseSensitive: false).hasMatch(trimmedRaw);
      final isBoldLine = RegExp(r'^\[b\][^\[]+\[/b\]$', caseSensitive: false)
          .hasMatch(trimmedRaw);

      final cleaned = toReadableText(trimmedRaw);
      if (cleaned.isEmpty) continue;

      if ((isSizeHeading || isBoldLine) && cleaned.length <= 70) {
        flushBullets();
        flushPara();
        flushCode();
        out.add(BbcodeBlock(type: BbcodeBlockType.heading, content: cleaned));
        continue;
      }

      // 判断是否为列表项
      if (cleaned.startsWith('• ')) {
        flushPara();
        flushCode();
        currentBullets.add(cleaned.substring(2).trim());
        continue;
      }

      // 判断是否为配置项/代码行（如 "EnableFoo": true 或 EnableFoo = false）
      if (_looksLikeConfigOrCode(cleaned)) {
        flushBullets();
        flushPara();
        currentCode.add(cleaned);
        continue;
      }

      flushBullets();
      flushCode();
      currentPara.add(cleaned);
    }

    flushBullets();
    flushPara();
    flushCode();
  }

  /// 检测单行是否属于 JSON 配置项或键值设置（保留原样，不交给机翻变成“默认=假”）
  static bool _looksLikeConfigOrCode(String line) {
    if (RegExp(r'^"?[A-Za-z0-9_.\-]+"?\s*[:=]\s*(true|false|null|\d+|\[|\{|".*")[,;]?$',
            caseSensitive: false)
        .hasMatch(line)) {
      return true;
    }
    if (line == '{' || line == '}' || line == '},' || line == '[' || line == ']') {
      return true;
    }
    return false;
  }

  /// 将 BBCode 清洗为干净纯文本
  static String toReadableText(String raw) {
    if (raw.trim().isEmpty) return '';
    var text = raw
        .replaceAll('<br />', '\n')
        .replaceAll('<br/>', '\n')
        .replaceAll('<br>', '\n')
        .replaceAll('\r\n', '\n');

    text = text.replaceAll(RegExp(r'\[\*\]'), '\n• ');
    text = text.replaceAllMapped(
      RegExp(r'\[url=([^\]]+)\](.*?)\[/url\]',
          caseSensitive: false, dotAll: true),
      (m) => '${m.group(2)?.trim() ?? ''} (${m.group(1)?.trim() ?? ''})',
    );
    text = text.replaceAll(
        RegExp(r'\[img\].*?\[/img\]', caseSensitive: false, dotAll: true), '');
    text = text.replaceAll(RegExp(r'\[/?[a-zA-Z0-9_\-\*]+(?:=[^\]]*)?\]'), '');
    text = text
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');
    text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return text;
  }

  /// 从长文描述中提取结构化要点（最多取前 4 条核心要点/段落），用于“结构化简报”
  static List<String> extractKeyHighlights(String summary, String description) {
    final cleaned = toReadableText(description);
    final lines = cleaned
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.length >= 12)
        .toList();

    final highlights = <String>[];
    for (final line in lines) {
      if (line.startsWith('•')) {
        final item = line.replaceFirst('•', '').trim();
        if (item.length >= 8 &&
            item.length <= 220 &&
            !_isNoiseLine(item) &&
            !_looksLikeConfigOrCode(item)) {
          highlights.add(item);
          if (highlights.length >= 4) break;
        }
      }
    }

    if (highlights.length < 3) {
      for (final line in lines) {
        if (!line.startsWith('•') &&
            line.length >= 20 &&
            line.length <= 260 &&
            !_isNoiseLine(line) &&
            !_looksLikeConfigOrCode(line) &&
            line != summary.trim()) {
          highlights.add(line);
          if (highlights.length >= 4) break;
        }
      }
    }
    return highlights;
  }

  static bool _isNoiseLine(String line) {
    final lower = line.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.contains('patreon.com') ||
        lower.contains('ko-fi.com') ||
        lower.contains('buymeacoffee');
  }
}
