import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../../models/mod_models.dart';
import '../../services/account_sync_service.dart';
import '../../services/announcement_service.dart';
import '../../services/app_update_service.dart';
import '../../services/download_manager_service.dart';
import '../../services/mod_installer_service.dart';
import '../../services/nexus_api_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_compat_service.dart';
import '../../services/translation_service.dart';
import '../theme/stardew_theme.dart';
import '../widgets/mod_card.dart';
import 'local_mods_page.dart';
import 'mod_detail_page.dart';
import 'profile_page.dart';

/// 星露谷NW 主界面（自适应 Windows 宽屏侧边栏 + Android 手机底部导航）
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.settingsService,
    required this.apiService,
    required this.compatService,
    required this.translationService,
    required this.installerService,
    required this.downloadManager,
    required this.accountSyncService,
    required this.updateService,
    required this.announcementService,
  });

  final SettingsService settingsService;
  final NexusApiService apiService;
  final SmapiCompatService compatService;
  final TranslationService translationService;
  final ModInstallerService installerService;
  final DownloadManagerService downloadManager;
  final AccountSyncService accountSyncService;
  final AppUpdateService updateService;
  final AnnouncementService announcementService;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _navIndex = 0;

  // 探索页筛选与分页状态
  ModCategoryGroup _selectedCategory = ModCategoryGroup.allGroups.first;
  ModSortOption _selectedSort = ModSortOption.endorsements;
  final TextEditingController _searchController = TextEditingController();
  String _activeKeyword = '';

  final List<NexusMod> _mods = [];
  int _totalCount = 0;
  int _offset = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMsg;
  int _lastForcedPopupId = 0;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    widget.settingsService.addListener(_onServiceChanged);
    widget.compatService.addListener(_onServiceChanged);
    widget.downloadManager.addListener(_onServiceChanged);
    widget.updateService.addListener(_onServiceChanged);
    widget.announcementService.addListener(_onAnnouncementChanged);
    _fetchFirstPage();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowForcedAnnouncement());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    widget.settingsService.removeListener(_onServiceChanged);
    widget.compatService.removeListener(_onServiceChanged);
    widget.downloadManager.removeListener(_onServiceChanged);
    widget.updateService.removeListener(_onServiceChanged);
    widget.announcementService.removeListener(_onAnnouncementChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _onAnnouncementChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeShowForcedAnnouncement();
  }

  /// 仅当作者在云端公告显式设置 forcePopup=true 且用户未读时，自动弹出一次公告窗口；
  /// 默认情况（forcePopup=false）绝不强制弹出，只在「公告」按钮亮小红点提醒。
  void _maybeShowForcedAnnouncement() {
    if (!mounted || !widget.announcementService.shouldForcePopup) return;
    final latest = widget.announcementService.latestAnnouncement;
    if (latest == null || latest.id == _lastForcedPopupId) return;
    _lastForcedPopupId = latest.id;
    _openAnnouncementDialog();
  }

  Future<void> _openAnnouncementDialog() async {
    await widget.announcementService.markLatestRead();
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: widget.announcementService,
        builder: (ctx, _) {
          final theme = Theme.of(ctx);
          final list = widget.announcementService.announcements;
          final latest = widget.announcementService.latestAnnouncement;
          final older = list.length > 1 ? list.sublist(1) : <AppAnnouncement>[];
          return AlertDialog(
            title: Row(
              children: [
                Icon(
                  Icons.campaign_rounded,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                const Expanded(child: Text('星露谷NW 公告栏')),
                IconButton(
                  tooltip: '刷新最新公告',
                  icon: widget.announcementService.isRefreshing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 19),
                  onPressed: widget.announcementService.isRefreshing
                      ? null
                      : () async {
                          await widget.announcementService
                              .refreshInBackground();
                          await widget.announcementService.markLatestRead();
                        },
                ),
              ],
            ),
            content: SizedBox(
              width: 460,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 440),
                child: SingleChildScrollView(
                  child: latest == null
                      ? const Text('暂无公告')
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    latest.tag,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color:
                                          theme.colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                                if (latest.date.isNotEmpty)
                                  Text(
                                    latest.date,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.outline,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              latest.title,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: SelectableText(
                                latest.content,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  height: 1.6,
                                ),
                              ),
                            ),
                            if (older.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                '往期公告',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.outline,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              ...older.map(
                                (item) => ExpansionTile(
                                  tilePadding: EdgeInsets.zero,
                                  dense: true,
                                  title: Text(
                                    item.title,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: item.date.isNotEmpty
                                      ? Text(
                                          item.date,
                                          style: const TextStyle(fontSize: 10.5),
                                        )
                                      : null,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: SelectableText(
                                        item.content,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          height: 1.5,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('我知道了'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _onScroll() {
    if (_loading || _loadingMore || _mods.length >= _totalCount) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 320) {
      _fetchNextPage();
    }
  }

  /// 智能解析搜索框输入：支持纯数字 ID 直达、N 网链接直达、中文/英文关键词搜索
  Future<void> _handleSearchSubmit(String rawInput) async {
    final input = rawInput.trim();
    if (input.isEmpty) {
      setState(() => _activeKeyword = '');
      await _fetchFirstPage();
      return;
    }

    // 1. 匹配纯数字 MOD 编号（如 1915）
    final pureId = int.tryParse(input);
    if (pureId != null && pureId > 0) {
      _openModDetailById(pureId);
      return;
    }

    // 2. 匹配 N 网链接中的编号（如 nexusmods.com/stardewvalley/mods/3753）
    final urlMatch =
        RegExp(r'nexusmods\.com/stardewvalley/mods/(\d+)', caseSensitive: false)
            .firstMatch(input);
    if (urlMatch != null) {
      final id = int.tryParse(urlMatch.group(1)!);
      if (id != null) {
        _openModDetailById(id);
        return;
      }
    }

    // 3. 若包含中文，自动转为英文关键词去 N 网搜索
    String searchKey = input;
    if (RegExp(r'[\u4e00-\u9fa5]').hasMatch(input)) {
      searchKey = await widget.translationService.translateKeywordToEn(input);
      if (mounted && searchKey != input) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已自动将中文「$input」转为「$searchKey」进行检索'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }

    setState(() => _activeKeyword = searchKey);
    await _fetchFirstPage();
  }

  Future<void> _fetchFirstPage() async {
    setState(() {
      _loading = true;
      _errorMsg = null;
      _offset = 0;
      _mods.clear();
    });
    try {
      final result = await widget.apiService.fetchMods(
        categoryGroup: _selectedCategory,
        sort: _selectedSort,
        keyword: _activeKeyword,
        offset: 0,
        count: 24,
      );
      if (!mounted) return;
      setState(() {
        _mods.addAll(result.mods);
        _totalCount = result.totalCount;
        _offset = result.mods.length;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMsg = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _fetchNextPage() async {
    setState(() => _loadingMore = true);
    try {
      final result = await widget.apiService.fetchMods(
        categoryGroup: _selectedCategory,
        sort: _selectedSort,
        keyword: _activeKeyword,
        offset: _offset,
        count: 24,
      );
      if (!mounted) return;
      setState(() {
        _mods.addAll(result.mods);
        _totalCount = result.totalCount;
        _offset += result.mods.length;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  void _openModDetail(NexusMod mod) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ModDetailPage(
          modId: mod.modId,
          initialMod: mod,
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
        ),
      ),
    );
  }

  void _openModDetailById(int modId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ModDetailPage(
          modId: modId,
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width >= 840;
    final activeDownloads = widget.downloadManager.downloadingCount;
    final hasUpdate = widget.updateService.hasAvailableUpdate;

    final body = IndexedStack(
      index: _navIndex,
      children: [
        _buildExploreTab(context),
        LocalModsPage(
          settingsService: widget.settingsService,
          installerService: widget.installerService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          downloadManager: widget.downloadManager,
        ),
        ProfilePage(
          settingsService: widget.settingsService,
          apiService: widget.apiService,
          compatService: widget.compatService,
          translationService: widget.translationService,
          installerService: widget.installerService,
          downloadManager: widget.downloadManager,
          accountSyncService: widget.accountSyncService,
          updateService: widget.updateService,
        ),
      ],
    );

    Widget profileIcon(IconData icon) {
      if (activeDownloads > 0) {
        return Badge(
          isLabelVisible: true,
          label: Text('$activeDownloads'),
          child: Icon(icon),
        );
      }
      if (hasUpdate) {
        return Badge(
          smallSize: 8,
          backgroundColor: Colors.redAccent,
          child: Icon(icon),
        );
      }
      return Icon(icon);
    }

    if (isWide) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: _navIndex,
              onDestinationSelected: (i) => setState(() => _navIndex = i),
              labelType: NavigationRailLabelType.all,
              leading: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.asset(
                        'assets/icon/app_icon.png',
                        width: 42,
                        height: 42,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '星露谷NW',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              destinations: [
                const NavigationRailDestination(
                  icon: Icon(Icons.explore_outlined),
                  selectedIcon: Icon(Icons.explore_rounded),
                  label: Text('MOD 广场'),
                ),
                const NavigationRailDestination(
                  icon: Icon(Icons.extension_outlined),
                  selectedIcon: Icon(Icons.extension_rounded),
                  label: Text('本地模组'),
                ),
                NavigationRailDestination(
                  icon: profileIcon(Icons.person_outline_rounded),
                  selectedIcon: profileIcon(Icons.person_rounded),
                  label: const Text('我的'),
                ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: body),
          ],
        ),
      );
    }

    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _navIndex,
        onDestinationSelected: (i) => setState(() => _navIndex = i),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.explore_outlined),
            selectedIcon: Icon(Icons.explore_rounded),
            label: 'MOD 广场',
          ),
          const NavigationDestination(
            icon: Icon(Icons.extension_outlined),
            selectedIcon: Icon(Icons.extension_rounded),
            label: '本地模组',
          ),
          NavigationDestination(
            icon: profileIcon(Icons.person_outline_rounded),
            selectedIcon: profileIcon(Icons.person_rounded),
            label: '我的',
          ),
        ],
      ),
    );
  }

  /// 标签页 1：MOD 探索广场（搜索 + 大类 + 排序 + 1.6 兼容过滤 + 响应式卡片网格）
  Widget _buildExploreTab(BuildContext context) {
    final settings = widget.settingsService.settings;
    final visibleMods = _mods;

    return SafeArea(
      child: Column(
        children: [
          // 顶部紧凑搜索栏 + 单行并列「分类 ▾ / 排序 ▾ / 1.6兼容」筛选栏
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchController,
                        textInputAction: TextInputAction.search,
                        onSubmitted: _handleSearchSubmit,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          hintText: '搜关键词、中文名或编号（如 1915）',
                          hintStyle: const TextStyle(fontSize: 12.5),
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          suffixIcon: _searchController.text.isNotEmpty ||
                                  _activeKeyword.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 16),
                                  onPressed: () {
                                    _searchController.clear();
                                    _handleSearchSubmit('');
                                  },
                                )
                              : null,
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      height: 36,
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        onPressed: () =>
                            _handleSearchSubmit(_searchController.text),
                        child: const Text('搜索', style: TextStyle(fontSize: 12.5)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                // 单行紧凑筛选工具条：分类下拉 + 排序下拉 + 1.6兼容 + 总数
                SizedBox(
                  height: 32,
                  child: Row(
                    children: [
                      // 1. 分类下拉选择器
                      _buildCompactDropdown<ModCategoryGroup>(
                        context: context,
                        value: _selectedCategory,
                        items: ModCategoryGroup.allGroups
                            .map(
                              (g) => DropdownMenuItem(
                                value: g,
                                child: Text(
                                  g.id == 'all' ? '分类: 全部' : g.label,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (g) {
                          if (g != null && g.id != _selectedCategory.id) {
                            setState(() => _selectedCategory = g);
                            _fetchFirstPage();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                      // 2. 排序下拉选择器（与分类并列）
                      _buildCompactDropdown<ModSortOption>(
                        context: context,
                        value: _selectedSort,
                        items: ModSortOption.values
                            .map(
                              (opt) => DropdownMenuItem(
                                value: opt,
                                child: Text(
                                  opt.label,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val != null && val != _selectedSort) {
                            setState(() => _selectedSort = val);
                            _fetchFirstPage();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                      // 3. 公告按钮（位于热门赞赏右侧；默认仅在未读时显示小红点，不强制弹出）
                      _buildAnnouncementButton(context),
                      const Spacer(),
                      if (_totalCount > 0)
                        Text(
                          StardewTheme.formatCount(_totalCount),
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                      SizedBox(
                        width: 28,
                        height: 28,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          tooltip: '刷新列表',
                          onPressed: _fetchFirstPage,
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // 内容网格区
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _errorMsg != null
                    ? _buildErrorView(_errorMsg!)
                    : visibleMods.isEmpty
                        ? const Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.inbox_outlined, size: 48),
                                SizedBox(height: 12),
                                Text('没有找到匹配的 MOD'),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _fetchFirstPage,
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final w = constraints.maxWidth;
                                final isDesktop = Platform.isWindows ||
                                    Platform.isMacOS ||
                                    Platform.isLinux;
                                // 桌面端单独调紧凑：普通窗口一排 4 个、全屏宽屏一排 5~6 个；手机端保持原紧凑宫格不变
                                final int crossCount;
                                final double ratio;
                                if (isDesktop) {
                                  crossCount = w >= 1560
                                      ? 6
                                      : (w >= 1220
                                          ? 5
                                          : (w >= 820
                                              ? 4
                                              : (w >= 580 ? 3 : 2)));
                                  ratio = w >= 1220
                                      ? 0.82
                                      : (w >= 820 ? 0.80 : 0.74);
                                } else {
                                  crossCount = w >= 860 ? 3 : 2;
                                  ratio = w < 600 ? 0.68 : 0.76;
                                }
                                return GridView.builder(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    2,
                                    10,
                                    16,
                                  ),
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: crossCount,
                                    crossAxisSpacing: 8,
                                    mainAxisSpacing: 8,
                                    childAspectRatio: ratio,
                                  ),
                                  itemCount:
                                      visibleMods.length + (_loadingMore ? 1 : 0),
                                  itemBuilder: (_, idx) {
                                    if (idx >= visibleMods.length) {
                                      return const Center(
                                        child: Padding(
                                          padding: EdgeInsets.all(16),
                                          child: CircularProgressIndicator(),
                                        ),
                                      );
                                    }
                                    final mod = visibleMods[idx];
                                    return ModCard(
                                      mod: mod,
                                      compat: widget.compatService
                                          .lookupForMod(mod),
                                      translationService:
                                          widget.translationService,
                                      autoTranslate: settings.autoTranslate,
                                      isFavorite: widget.settingsService
                                          .isFavorite(mod.modId),
                                      onTap: () => _openModDetail(mod),
                                      onToggleFavorite: () => widget
                                          .settingsService
                                          .toggleFavorite(mod),
                                    );
                                  },
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnnouncementButton(BuildContext context) {
    final hasUnread = widget.announcementService.hasUnread;
    final theme = Theme.of(context);
    return Badge(
      isLabelVisible: hasUnread,
      smallSize: 7,
      backgroundColor: Colors.redAccent,
      offset: const Offset(-2, 2),
      child: Material(
        color: theme.cardColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openAnnouncementDialog,
          child: SizedBox(
            height: 30,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.campaign_outlined,
                    size: 15,
                    color: hasUnread
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  const Text(
                    '公告',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactDropdown<T>({
    required BuildContext context,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          iconSize: 16,
          borderRadius: BorderRadius.circular(10),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildErrorView(String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off_rounded, size: 52, color: Colors.orange),
            const SizedBox(height: 12),
            Text(
              msg,
              textAlign: TextAlign.center,
              style: const TextStyle(height: 1.5),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              children: [
                FilledButton.icon(
                  onPressed: _fetchFirstPage,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('重新连接'),
                ),
                OutlinedButton.icon(
                  onPressed: () => setState(() => _navIndex = 2),
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('检查代理设置'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
