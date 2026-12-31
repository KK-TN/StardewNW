import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';
import '../theme/stardew_theme.dart';

/// SMAPI 1.6 兼容性状态标签徽章
class CompatBadge extends StatelessWidget {
  const CompatBadge({
    super.key,
    required this.compat,
    this.compact = false,
  });

  final SmapiCompatibility compat;
  final bool compact;

  IconData _iconFor(SmapiCompatStatus status) {
    switch (status) {
      case SmapiCompatStatus.compatible:
        return Icons.check_circle_rounded;
      case SmapiCompatStatus.unofficial:
      case SmapiCompatStatus.workaround:
        return Icons.warning_amber_rounded;
      case SmapiCompatStatus.broken:
      case SmapiCompatStatus.abandoned:
        return Icons.cancel_rounded;
      case SmapiCompatStatus.unknown:
        return Icons.help_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = StardewTheme.compatColor(compat.status);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1.5 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_iconFor(compat.status), size: compact ? 11 : 14, color: color),
          const SizedBox(width: 3),
          Text(
            compat.status.shortLabel,
            style: TextStyle(
              fontSize: compact ? 10 : 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// PC 端 / 安卓手机端适配状态标签徽章（与 1.6 兼容并列展示，帮助手机玩家避坑）
class PlatformSupportBadge extends StatelessWidget {
  const PlatformSupportBadge({
    super.key,
    required this.compat,
    this.compact = false,
  });

  final SmapiCompatibility compat;
  final bool compact;

  Color _colorFor(ModPlatformSupport support) {
    switch (support) {
      case ModPlatformSupport.pcAndAndroid:
        return const Color(0xFF1B8A5A);
      case ModPlatformSupport.androidCaution:
        return const Color(0xFFD97706);
      case ModPlatformSupport.pcOnly:
        return const Color(0xFFC62828);
    }
  }

  IconData _iconFor(ModPlatformSupport support) {
    switch (support) {
      case ModPlatformSupport.pcAndAndroid:
        return Icons.devices_rounded;
      case ModPlatformSupport.androidCaution:
        return Icons.phone_android_rounded;
      case ModPlatformSupport.pcOnly:
        return Icons.desktop_windows_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final support = compat.platformSupport;
    final color = _colorFor(support);
    final tooltip = compat.platformReason.isNotEmpty
        ? compat.platformReason
        : support.defaultHint;

    return Tooltip(
      message: tooltip,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 5 : 8,
          vertical: compact ? 1.5 : 4,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_iconFor(support), size: compact ? 11 : 14, color: color),
            const SizedBox(width: 3),
            Text(
              compact ? support.compactLabel : support.fullLabel,
              style: TextStyle(
                fontSize: compact ? 10 : 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
