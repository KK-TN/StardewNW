import 'package:material_ui/material_ui.dart';
import '../../services/announcement_service.dart';

/// 公告中心列表页：一条一条清晰卡片排列，支持逐条未读小红点，点击进入对应单条公告详情页
class AnnouncementsPage extends StatelessWidget {
  const AnnouncementsPage({
    super.key,
    required this.announcementService,
  });

  final AnnouncementService announcementService;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: announcementService,
      builder: (context, _) {
        final theme = Theme.of(context);
        final list = announcementService.announcements;
        final unreadCount = announcementService.unreadCount;

        return Scaffold(
          appBar: AppBar(
            title: Text(unreadCount > 0 ? '公告中心 ($unreadCount 未读)' : '公告中心'),
            actions: [
              if (unreadCount > 0)
                TextButton.icon(
                  onPressed: () => announcementService.markAllRead(),
                  icon: const Icon(Icons.done_all_rounded, size: 17),
                  label: const Text('全部已读'),
                ),
              IconButton(
                tooltip: '刷新最新公告',
                onPressed: announcementService.isRefreshing
                    ? null
                    : () => announcementService.refreshInBackground(),
                icon: announcementService.isRefreshing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          body: list.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.campaign_outlined, size: 48),
                      SizedBox(height: 10),
                      Text('暂无系统公告'),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 780),
                    child: RefreshIndicator(
                      onRefresh: () =>
                          announcementService.refreshInBackground(),
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
                        itemCount: list.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final item = list[idx];
                          final unread = announcementService.isUnread(item.id);
                          return _buildAnnouncementRow(
                            context,
                            theme,
                            item,
                            unread,
                          );
                        },
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }

  Widget _buildAnnouncementRow(
    BuildContext context,
    ThemeData theme,
    AppAnnouncement item,
    bool unread,
  ) {
    final tagColor =
        item.forcePopup ? Colors.redAccent : theme.colorScheme.primary;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          announcementService.markRead(item.id);
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => AnnouncementDetailPage(announcement: item),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 顶行：未读红点 + 标签 + 日期
                    Row(
                      children: [
                        if (unread) ...[
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Colors.redAccent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: tagColor.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            item.tag,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: tagColor,
                            ),
                          ),
                        ),
                        if (item.forcePopup) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '置顶重要',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Colors.orange.shade900,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (item.date.isNotEmpty)
                          Text(
                            item.date,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // 公告标题
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: unread ? FontWeight.w800 : FontWeight.w600,
                        color: unread
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // 两行预览摘要
                    Text(
                      item.previewText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单条公告详情阅读页：独立清爽的文章排版，专注阅读当前点进的这一条公告
class AnnouncementDetailPage extends StatelessWidget {
  const AnnouncementDetailPage({
    super.key,
    required this.announcement,
  });

  final AppAnnouncement announcement;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tagColor =
        announcement.forcePopup ? Colors.redAccent : theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(title: const Text('公告详情')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: tagColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              announcement.tag,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: tagColor,
                              ),
                            ),
                          ),
                          if (announcement.date.isNotEmpty)
                            Text(
                              '发布于 ${announcement.date}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: theme.colorScheme.outline,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SelectableText(
                        announcement.title,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          height: 1.35,
                        ),
                      ),
                      const Divider(height: 24),
                      SelectableText(
                        announcement.content,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.7,
                        ),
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
