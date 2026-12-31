import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';

/// 星露谷NW 精致紧凑主题（田园森林绿 + 暖羊皮纸 / 护眼深苔藓）
class StardewTheme {
  static const Color forestGreen = Color(0xFF2E7D32);
  static const Color honeyGold = Color(0xFFD9822B);
  static const Color parchmentBg = Color(0xFFF6F3EB);
  static const Color cardCream = Color(0xFFFFFFFF);
  static const Color darkMossBg = Color(0xFF141A15);
  static const Color darkCardBg = Color(0xFF1E261F);

  static ThemeData lightTheme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: forestGreen,
      secondary: honeyGold,
      brightness: Brightness.light,
      surface: parchmentBg,
    );
    return ThemeData(
      useMaterial3: true,
      visualDensity: VisualDensity.compact,
      colorScheme: scheme,
      scaffoldBackgroundColor: parchmentBg,
      textTheme: _compactTextTheme(ThemeData.light().textTheme),
      cardTheme: CardThemeData(
        color: cardCream,
        elevation: 0.8,
        margin: EdgeInsets.zero,
        shadowColor: Colors.black.withValues(alpha: 0.08),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: Colors.black.withValues(alpha: 0.06)),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: parchmentBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: 48,
        titleTextStyle: TextStyle(
          color: Color(0xFF1B2B1C),
          fontSize: 16.5,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: Color(0xFF1B2B1C), size: 21),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 54,
        labelTextStyle: WidgetStatePropertyAll(
          const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: forestGreen, width: 1.4),
        ),
      ),
    );
  }

  static ThemeData darkTheme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF66BB6A),
      secondary: const Color(0xFFFFB74D),
      brightness: Brightness.dark,
      surface: darkMossBg,
    );
    return ThemeData(
      useMaterial3: true,
      visualDensity: VisualDensity.compact,
      colorScheme: scheme,
      scaffoldBackgroundColor: darkMossBg,
      textTheme: _compactTextTheme(ThemeData.dark().textTheme),
      cardTheme: CardThemeData(
        color: darkCardBg,
        elevation: 0.8,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: darkMossBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: 48,
        titleTextStyle: TextStyle(
          color: Color(0xFFE8F5E9),
          fontSize: 16.5,
          fontWeight: FontWeight.w700,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 54,
        labelTextStyle: WidgetStatePropertyAll(
          const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: darkCardBg,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
      ),
    );
  }

  /// 全局统一紧凑字体层级，确保 MOD 广场、本地模组、我的、详情页字号完全一致
  static TextTheme _compactTextTheme(TextTheme base) {
    return base.copyWith(
      headlineSmall: base.headlineSmall?.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
      titleLarge: base.titleLarge?.copyWith(fontSize: 15.5, fontWeight: FontWeight.w700),
      titleMedium: base.titleMedium?.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
      titleSmall: base.titleSmall?.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
      bodyLarge: base.bodyLarge?.copyWith(fontSize: 13),
      bodyMedium: base.bodyMedium?.copyWith(fontSize: 12.5),
      bodySmall: base.bodySmall?.copyWith(fontSize: 11.5),
      labelLarge: base.labelLarge?.copyWith(fontSize: 12.5),
      labelMedium: base.labelMedium?.copyWith(fontSize: 11.5),
      labelSmall: base.labelSmall?.copyWith(fontSize: 10.5),
    );
  }

  /// 获取 SMAPI 兼容性状态对应颜色
  static Color compatColor(SmapiCompatStatus status) {
    switch (status) {
      case SmapiCompatStatus.compatible:
        return const Color(0xFF2E7D32);
      case SmapiCompatStatus.unofficial:
      case SmapiCompatStatus.workaround:
        return const Color(0xFFE67E22);
      case SmapiCompatStatus.broken:
      case SmapiCompatStatus.abandoned:
        return const Color(0xFFC62828);
      case SmapiCompatStatus.unknown:
        return const Color(0xFF607D8B);
    }
  }

  /// 格式化下载量/赞赏数（如 1.2万）
  static String formatCount(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(1)}亿';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    return '$n';
  }
}
