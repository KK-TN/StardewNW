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
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_iconFor(compat.status), size: compact ? 12 : 14, color: color),
          const SizedBox(width: 4),
          Text(
            compat.status.shortLabel,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
