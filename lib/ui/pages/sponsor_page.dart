import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 支持作者（赞助与打赏）子页面，离线内置微信赞赏码与支付宝收款码
class SponsorPage extends StatelessWidget {
  const SponsorPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.of(context).size.width >= 640;

    Widget qrCard({
      required String title,
      required String assetPath,
      required Color accent,
    }) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.qr_code_2_rounded, size: 17, color: accent),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  assetPath,
                  width: 220,
                  fit: BoxFit.contain,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('支持作者')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      const Text(
                        '🍺 请开发者喝杯星之果实酒吧的啤酒',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '星露谷NW 坚持永久开源免费、零广告、零后端收费。\n'
                        '如果这个工具帮你在星露谷找 MOD、装 MOD 省下了大量时间和精力，欢迎去 GitHub 点一颗 Star ⭐ 或随心打赏支持，每一份鼓励都是持续维护与适配新版星露谷的最大动力！🌱',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.55,
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => launchUrl(
                          Uri.parse('https://github.com/KK-TN/StardewNW'),
                          mode: LaunchMode.externalApplication,
                        ),
                        icon: const Icon(Icons.star_border_rounded, size: 17),
                        label: const Text('前往 GitHub 仓库点 Star'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (isWide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: qrCard(
                        title: '微信赞赏码',
                        assetPath: 'docs/sponsor/wechat.jpg',
                        accent: const Color(0xFF07C160),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: qrCard(
                        title: '支付宝收款码',
                        assetPath: 'docs/sponsor/alipay.jpg',
                        accent: const Color(0xFF1677FF),
                      ),
                    ),
                  ],
                )
              else ...[
                qrCard(
                  title: '微信赞赏码',
                  assetPath: 'docs/sponsor/wechat.jpg',
                  accent: const Color(0xFF07C160),
                ),
                const SizedBox(height: 10),
                qrCard(
                  title: '支付宝收款码',
                  assetPath: 'docs/sponsor/alipay.jpg',
                  accent: const Color(0xFF1677FF),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
