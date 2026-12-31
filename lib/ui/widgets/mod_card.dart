import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';
import '../../services/translation_service.dart';
import '../theme/stardew_theme.dart';
import 'compat_badge.dart';

/// 精致紧凑型 MOD 卡片（专为手机双列宫格与桌面多列网格优化）
class ModCard extends StatefulWidget {
  const ModCard({
    super.key,
    required this.mod,
    required this.compat,
    required this.translationService,
    required this.autoTranslate,
    required this.isFavorite,
    required this.onTap,
    required this.onToggleFavorite,
  });

  final NexusMod mod;
  final SmapiCompatibility compat;
  final TranslationService translationService;
  final bool autoTranslate;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;

  @override
  State<ModCard> createState() => _ModCardState();
}

class _ModCardState extends State<ModCard> {
  String? _translatedSummary;
  String? _translatedName;

  @override
  void initState() {
    super.initState();
    _loadTranslations();
  }

  @override
  void didUpdateWidget(covariant ModCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mod.modId != widget.mod.modId ||
        oldWidget.autoTranslate != widget.autoTranslate) {
      _translatedSummary = null;
      _translatedName = null;
      _loadTranslations();
    }
  }

  void _loadTranslations() {
    if (!widget.autoTranslate) return;

    final cachedSummary = widget.translationService.getCached(widget.mod.summary);
    if (cachedSummary != null && cachedSummary.isNotEmpty) {
      _translatedSummary = cachedSummary;
    } else if (widget.mod.summary.trim().isNotEmpty) {
      widget.translationService.translateToZh(widget.mod.summary).then((zh) {
        if (mounted && zh.isNotEmpty) {
          setState(() => _translatedSummary = zh);
        }
      });
    }

    final cachedName = widget.translationService.getCached(widget.mod.name);
    if (cachedName != null && cachedName.isNotEmpty) {
      _translatedName = cachedName;
    } else if (widget.mod.name.trim().isNotEmpty) {
      widget.translationService.translateToZh(widget.mod.name).then((zh) {
        if (mounted && zh.isNotEmpty) {
          setState(() => _translatedName = zh);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mod = widget.mod;
    final displaySummary =
        (widget.autoTranslate && _translatedSummary != null)
            ? _translatedSummary!
            : (mod.summary.isNotEmpty ? mod.summary : '暂无简略说明');
    final displayTitle = (widget.autoTranslate &&
            _translatedName != null &&
            _translatedName != mod.name)
        ? _translatedName!
        : mod.name;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 顶部紧凑封面图
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (mod.pictureUrl.isNotEmpty)
                    CachedNetworkImage(
                      imageUrl: mod.pictureUrl,
                      fit: BoxFit.cover,
                      placeholder: (_, _) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Center(
                          child: Icon(Icons.image_outlined, size: 22),
                        ),
                      ),
                      errorWidget: (_, _, _) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Center(
                          child: Icon(Icons.broken_image_outlined, size: 22),
                        ),
                      ),
                    )
                  else
                    Container(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: const Center(
                        child: Icon(Icons.extension_outlined, size: 24),
                      ),
                    ),
                  Positioned(
                    top: 5,
                    left: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '#${mod.modId}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (mod.adultContent)
                    Positioned(
                      bottom: 5,
                      left: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red.shade700.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          '18+',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: widget.onToggleFavorite,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            widget.isFavorite
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            size: 14,
                            color: widget.isFavorite
                                ? Colors.redAccent
                                : Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 紧凑文字信息区
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        height: 1.22,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        CompatBadge(compat: widget.compat, compact: true),
                        PlatformSupportBadge(
                          compat: widget.compat,
                          compact: true,
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondaryContainer
                                .withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            ModCategoryGroup.translateRawCategory(
                              mod.categoryName,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.5,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: Text(
                        displaySummary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Icon(
                          Icons.thumb_up_alt_outlined,
                          size: 11,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          StardewTheme.formatCount(mod.endorsements),
                          style: const TextStyle(fontSize: 10),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.download_outlined,
                          size: 11,
                          color: theme.colorScheme.secondary,
                        ),
                        const SizedBox(width: 2),
                        Expanded(
                          child: Text(
                            StardewTheme.formatCount(mod.downloads),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
