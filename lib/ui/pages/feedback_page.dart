import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/app_log_service.dart';
import '../../services/app_update_service.dart';
import '../../services/settings_service.dart';

/// 双端「反馈 Bug 与建议」页面（飞书原生一键直投）
/// 玩家完全不需要 GitHub 账号、不需要跳网页、不需要加群、不需要加速器：
/// 填写完问题描述后直接点击「立即提交反馈」，1 秒将脱敏卡片消息送达开发者飞书。
class FeedbackPage extends StatefulWidget {
  const FeedbackPage({
    super.key,
    required this.settingsService,
    required this.dio,
  });

  final SettingsService settingsService;
  final Dio dio;

  /// 编译期从 GitHub Secret `FEISHU_FEEDBACK_WEBHOOK` 注入，绝不暴露在公开源码中
  static const String feishuWebhookUrl = String.fromEnvironment(
    'FEISHU_FEEDBACK_WEBHOOK',
    defaultValue: '',
  );

  static const String githubNewIssueUrl =
      'https://github.com/KK-TN/StardewNW/issues/new';

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _contactCtrl = TextEditingController();

  String _category = 'Bug 报错';
  bool _includeDiagnostics = true;
  bool _submitting = false;
  bool _submitted = false;

  static const List<({String label, String emoji, IconData icon})> _categories =
      [
    (label: 'Bug 报错', emoji: '🐛', icon: Icons.bug_report_rounded),
    (label: '登录/下载问题', emoji: '🌐', icon: Icons.cloud_off_rounded),
    (label: '手机端兼容反馈', emoji: '📱', icon: Icons.phone_android_rounded),
    (label: '功能建议', emoji: '💡', icon: Icons.lightbulb_outline_rounded),
  ];

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _contactCtrl.dispose();
    super.dispose();
  }

  /// 直投飞书机器人卡片消息（国内直连毫秒级送达，走直连不依赖外网代理）
  Future<void> _submitToFeishu() async {
    final desc = _descCtrl.text.trim();
    if (desc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先简单填写一下遇到的问题或建议内容再提交哦～')),
      );
      return;
    }

    final webhook = FeedbackPage.feishuWebhookUrl.trim();
    if (webhook.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前测试包尚未配置飞书推送通道，请点击下方备选方式提交或等待正式版发布。'),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final catObj = _categories.firstWhere(
        (c) => c.label == _category,
        orElse: () => _categories.first,
      );
      final title = _titleCtrl.text.trim().isNotEmpty
          ? _titleCtrl.text.trim()
          : '玩家反馈';
      final contact = _contactCtrl.text.trim();
      final platformName = Platform.isAndroid
          ? 'Android 手机端'
          : (Platform.isWindows ? 'Windows 桌面端' : Platform.operatingSystem);

      final contentBuf = StringBuffer()
        ..writeln('**反馈类型**：${catObj.emoji} $_category')
        ..writeln('**设备平台**：$platformName · v${AppUpdateService.currentVersion}')
        ..writeln('**问题标题**：$title')
        ..writeln()
        ..writeln('**详细描述**：')
        ..writeln(desc);

      if (contact.isNotEmpty) {
        contentBuf
          ..writeln()
          ..writeln('**玩家联系方式（选填）**：$contact');
      }

      if (_includeDiagnostics) {
        var diag = AppLogService.instance.buildDiagnosticReport(
          settingsService: widget.settingsService,
          maxLogLines: 20,
        );
        if (diag.length > 2500) {
          diag = '${diag.substring(0, 2450)}\n...(日志已截断)';
        }
        contentBuf
          ..writeln()
          ..writeln('---')
          ..writeln(diag);
      }

      // 使用独立直连 Dio 发送到国内飞书服务器，避免外网代理影响国内送达
      final directDio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 12),
          receiveTimeout: const Duration(seconds: 15),
          headers: {'Content-Type': 'application/json; charset=utf-8'},
        ),
      );

      final isFlowWebhook =
          webhook.contains('/trigger-webhook/') || webhook.contains('/flow/');

      final Map<String, dynamic> payload;
      if (isFlowWebhook) {
        // 兼容「飞书多维表格自动化 / 飞书工作流 Webhook」扁平 JSON 结构
        payload = {
          'category': _category,
          'platform': platformName,
          'version': 'v${AppUpdateService.currentVersion}',
          'title': title,
          'description': desc,
          'contact': contact.isNotEmpty ? contact : '匿名玩家',
          'diagnostics': _includeDiagnostics
              ? AppLogService.instance.buildDiagnosticReport(
                  settingsService: widget.settingsService,
                  maxLogLines: 20,
                )
              : '未附带日志',
        };
      } else {
        // 兼容「飞书群自定义机器人 Webhook」交互卡片结构
        payload = {
          'msg_type': 'interactive',
          'card': {
            'header': {
              'title': {
                'tag': 'plain_text',
                'content': '${catObj.emoji} 星露谷NW 反馈 · $_category',
              },
              'template': _category == '功能建议' ? 'blue' : 'orange',
            },
            'elements': [
              {
                'tag': 'markdown',
                'content': contentBuf.toString(),
              },
            ],
          },
        };
      }

      final resp = await directDio.post<dynamic>(webhook, data: payload);
      final data = resp.data;
      final code = data is Map ? (data['code'] ?? data['StatusCode'] ?? 0) : 0;
      if (resp.statusCode != 200 || (code != 0 && code != '0')) {
        throw Exception('飞书接收返回异常 ($code)');
      }

      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submitted = true;
      });
      _titleCtrl.clear();
      _descCtrl.clear();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('🎉 提交成功！你的反馈已送达开发者，非常感谢支持！'),
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      AppLogService.instance.error('Feedback', '飞书反馈提交失败：$e');
      if (!mounted) return;
      setState(() => _submitting = false);
      messenger.showSnackBar(
        SnackBar(content: Text('发送失败，请检查网络后重试：$e')),
      );
    }
  }

  Future<void> _copyReportFallback() async {
    final desc = _descCtrl.text.trim();
    final diag = AppLogService.instance.buildDiagnosticReport(
      settingsService: widget.settingsService,
    );
    final text = '【$_category】${_titleCtrl.text.trim()}\n\n$desc\n\n$diag';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制脱敏诊断报告到剪贴板')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasWebhook = FeedbackPage.feishuWebhookUrl.trim().isNotEmpty;
    final diagPreview = AppLogService.instance.buildDiagnosticReport(
      settingsService: widget.settingsService,
      maxLogLines: 15,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('反馈 Bug 与建议')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 32),
            children: [
              // 顶部说明卡片
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          Icons.send_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '免注册 · 软件内一键直投开发者',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '无需任何账号、无需跳转网页或加群。遇到闪退、登录下载异常、或某款 MOD 手机端不兼容，写两句话点提交即可直达作者。诊断日志已自动脱敏，不含密码、Cookie 与 API Key。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              if (_submitted) ...[
                Card(
                  color: const Color(0xFF1B8A5A).withValues(alpha: 0.12),
                  child: const ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.check_circle_rounded,
                      color: Color(0xFF1B8A5A),
                    ),
                    title: Text(
                      '反馈已成功送达开发者！',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1B8A5A),
                      ),
                    ),
                    subtitle: Text('如需继续提交其他问题，直接在下方重新填写即可。'),
                  ),
                ),
                const SizedBox(height: 10),
              ],

              // 表单主体
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '1. 问题类型',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _categories.map((c) {
                          return ChoiceChip(
                            avatar: Icon(c.icon, size: 15),
                            label: Text(
                              c.label,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: _category == c.label,
                            onSelected: (_) =>
                                setState(() => _category = c.label),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        '2. 问题描述',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _titleCtrl,
                        decoration: const InputDecoration(
                          labelText: '简短标题（选填）',
                          hintText: '例如：MOD #3753 在安卓 SMAPI 安装后报错',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _descCtrl,
                        minLines: 4,
                        maxLines: 7,
                        decoration: const InputDecoration(
                          labelText: '详细说明 / 复现步骤（必填）',
                          hintText: '请描述你做了什么操作、屏幕提示了什么，或希望新增什么功能...',
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _contactCtrl,
                        decoration: const InputDecoration(
                          labelText: '你的称呼或联系邮箱（选填，不填完全匿名）',
                          hintText: '仅在需要回复或跟进时使用，留空即可匿名提交',
                        ),
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自动附带脱敏环境与最近错误日志（推荐）'),
                        subtitle: const Text('帮助作者精准定位设备型号、版本与报错原因'),
                        value: _includeDiagnostics,
                        onChanged: (v) =>
                            setState(() => _includeDiagnostics = v),
                      ),
                      if (_includeDiagnostics)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            '查看附带的脱敏诊断信息（日志 ${AppLogService.instance.entries.length} 条）',
                            style: const TextStyle(fontSize: 12),
                          ),
                          children: [
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: SelectableText(
                                diagPreview,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        height: 42,
                        child: FilledButton.icon(
                          onPressed: _submitting ? null : _submitToFeishu,
                          icon: _submitting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.send_rounded, size: 17),
                          label: Text(
                            _submitting
                                ? '正在发送给开发者...'
                                : (hasWebhook
                                    ? '直接提交反馈（免登录）'
                                    : '直接提交反馈（等待正式版通道生效）'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton.icon(
                            onPressed: _copyReportFallback,
                            icon: const Icon(Icons.copy_rounded, size: 14),
                            label: const Text('复制诊断日志',
                                style: TextStyle(fontSize: 11.5)),
                          ),
                          TextButton.icon(
                            onPressed: () => launchUrl(
                              Uri.parse(FeedbackPage.githubNewIssueUrl),
                              mode: LaunchMode.externalApplication,
                            ),
                            icon:
                                const Icon(Icons.open_in_new_rounded, size: 14),
                            label: const Text('GitHub Issues',
                                style: TextStyle(fontSize: 11.5)),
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
      ),
    );
  }
}
