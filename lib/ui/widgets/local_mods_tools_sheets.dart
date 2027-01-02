import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/local_mod_health_service.dart';
import '../../services/mod_export_service.dart';
import '../../services/mod_profile_service.dart';
import '../../services/mod_share_list_service.dart';
import '../../services/settings_service.dart';
import '../../services/smapi_log_analyzer_service.dart';

/// 1. 本地模组「缺失前置一键体检」弹窗（支持启用被禁用前置后弹窗内实时联动刷新）
class MissingDepsAuditSheet extends StatefulWidget {
  const MissingDepsAuditSheet({
    super.key,
    required this.entries,
    required this.zhNames,
    required this.onEnableDisabledMod,
    required this.onOpenOrSearchDependency,
    this.getLatestEntries,
    this.getLatestZhNames,
  });

  final List<ModDependencyAuditEntry> entries;
  final Map<String, String> zhNames;
  final Future<void> Function(String folderName) onEnableDisabledMod;
  final Future<void> Function(MissingDependencyIssue issue)
      onOpenOrSearchDependency;
  final List<ModDependencyAuditEntry> Function()? getLatestEntries;
  final Map<String, String> Function()? getLatestZhNames;

  @override
  State<MissingDepsAuditSheet> createState() => _MissingDepsAuditSheetState();
}

class _MissingDepsAuditSheetState extends State<MissingDepsAuditSheet> {
  late List<ModDependencyAuditEntry> _entries;
  late Map<String, String> _zhNames;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _entries = widget.entries;
    _zhNames = widget.zhNames;
  }

  void _syncLatest() {
    if (widget.getLatestEntries != null) {
      _entries = widget.getLatestEntries!();
    }
    if (widget.getLatestZhNames != null) {
      _zhNames = widget.getLatestZhNames!();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _entries;
    final zhNames = _zhNames;
    // 汇总被多个模组共同缺失的唯一前置清单，便于用户一目了然集中补装
    final uniqueMissing = <String, MissingDependencyIssue>{};
    for (final e in entries) {
      for (final iss in e.issues) {
        uniqueMissing.putIfAbsent(
          iss.requiredUniqueId.toLowerCase(),
          () => iss,
        );
      }
    }
    final disabledDeps = uniqueMissing.values
        .where((i) => i.kind == MissingDepKind.disabledLocally)
        .toList();

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.account_tree_outlined,
                    color: Color(0xFFDC2626),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '本地模组前置依赖体检',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          entries.isEmpty
                              ? '所有已启用模组的必需前置均已齐全！'
                              : '发现 ${entries.length} 个已启用模组缺少 ${uniqueMissing.length} 项必需前置',
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (disabledDeps.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD97706).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: const Color(0xFFD97706).withValues(alpha: 0.30),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.power_settings_new_rounded,
                        size: 18,
                        color: Color(0xFFB45309),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '其中有 ${disabledDeps.length} 个前置你其实已经安装了，只是目前处于禁用状态。',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFB45309),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (entries.isEmpty)
                const Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.verified_rounded,
                          size: 52,
                          color: Color(0xFF1B8A5A),
                        ),
                        SizedBox(height: 10),
                        Text(
                          '前置体检全部通过，放心进游戏种田吧！',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, idx) {
                      final entry = entries[idx];
                      final displayName =
                          zhNames[entry.folderName] ?? entry.modName;
                      return Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (displayName != entry.modName)
                                Text(
                                  entry.modName,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.outline,
                                  ),
                                ),
                              const SizedBox(height: 8),
                              ...entry.issues.map((iss) {
                                final isDisabled =
                                    iss.kind == MissingDepKind.disabledLocally;
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (isDisabled
                                            ? const Color(0xFFD97706)
                                            : const Color(0xFFDC2626))
                                        .withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${iss.kind.label}：${iss.friendlyName}',
                                              style: TextStyle(
                                                fontSize: 12.2,
                                                fontWeight: FontWeight.w700,
                                                color: isDisabled
                                                    ? const Color(0xFFB45309)
                                                    : const Color(0xFFB91C1C),
                                              ),
                                            ),
                                            Text(
                                              'UniqueID: ${iss.requiredUniqueId}',
                                              style: TextStyle(
                                                fontSize: 10.8,
                                                color:
                                                    theme.colorScheme.outline,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (isDisabled &&
                                          iss.disabledFolderName != null)
                                        FilledButton.tonal(
                                          style: FilledButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : () async {
                                                  setState(() => _busy = true);
                                                  await widget
                                                      .onEnableDisabledMod(
                                                    iss.disabledFolderName!,
                                                  );
                                                  if (!mounted) return;
                                                  setState(() {
                                                    _busy = false;
                                                    _syncLatest();
                                                  });
                                                },
                                          child: const Text(
                                            '一键启用',
                                            style: TextStyle(fontSize: 11.5),
                                          ),
                                        )
                                      else
                                        FilledButton.tonal(
                                          style: FilledButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                          ),
                                          onPressed: () async {
                                            Navigator.pop(ctx);
                                            await widget
                                                .onOpenOrSearchDependency(iss);
                                          },
                                          child: Text(
                                            iss.knownNexusId != null
                                                ? '去安装 #${iss.knownNexusId}'
                                                : '去 N 网找前置',
                                            style:
                                                const TextStyle(fontSize: 11.5),
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              }),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 2. SMAPI 日志「红字崩溃急救箱」弹窗（自动对照当前硬盘 Mods 目录过滤已卸载/已禁用/已补齐前置的历史报错）
class SmapiLogDoctorSheet extends StatefulWidget {
  const SmapiLogDoctorSheet({
    super.key,
    required this.modsDir,
    required this.useAndroidShizuku,
    required this.installedMods,
    required this.onDisableLocalMod,
    required this.onSearchOrOpenMod,
    this.getLatestInstalledMods,
    this.hasLocalModsSnapshot = true,
  });

  final String modsDir;
  final bool useAndroidShizuku;
  final List<LocalModHealthInput> installedMods;
  final Future<void> Function(String folderName) onDisableLocalMod;
  final Future<void> Function(String modNameOrUniqueId, {int? knownNexusId})
      onSearchOrOpenMod;
  final List<LocalModHealthInput> Function()? getLatestInstalledMods;
  final bool hasLocalModsSnapshot;

  @override
  State<SmapiLogDoctorSheet> createState() => _SmapiLogDoctorSheetState();
}

class _SmapiLogDoctorSheetState extends State<SmapiLogDoctorSheet> {
  bool _loading = true;
  String? _loadError;
  SmapiRawLogLoadResult? _rawLog;
  bool _isLocalAutoLog = true;
  SmapiLogReport? _report;
  final Set<String> _disabledInSession = {};

  List<LocalModHealthInput> get _liveInstalledMods =>
      widget.getLatestInstalledMods?.call() ?? widget.installedMods;

  @override
  void initState() {
    super.initState();
    _loadDefaultLog();
  }

  void _reanalyzeCurrentRawLog() {
    final raw = _rawLog;
    if (raw == null || !raw.found) return;
    final rep = SmapiLogAnalyzerService.analyzeLogText(
      raw.content,
      logPath: raw.path,
      lastModified: raw.lastModified,
      installedMods: _liveInstalledMods,
      hasLocalModsSnapshot: widget.hasLocalModsSnapshot && _isLocalAutoLog,
    );
    setState(() {
      _loading = false;
      _report = rep;
    });
  }

  Future<void> _loadDefaultLog() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    final raw = await SmapiLogAnalyzerService.loadLatestLog(
      modsDir: widget.modsDir,
      useAndroidShizuku: widget.useAndroidShizuku,
    );
    if (!mounted) return;
    if (!raw.found) {
      setState(() {
        _loading = false;
        _rawLog = null;
        _report = null;
        _loadError = raw.errorMessage ?? '未找到 SMAPI 日志文件。';
      });
      return;
    }
    _rawLog = raw;
    _isLocalAutoLog = true;
    _reanalyzeCurrentRawLog();
  }

  Future<void> _pickManualLogFile() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 SMAPI-latest.txt 或 SMAPI-crash.txt 日志文件',
      type: FileType.custom,
      allowedExtensions: const ['txt', 'log'],
    );
    final path = res?.files.single.path;
    if (path == null || path.isEmpty || !mounted) return;

    setState(() {
      _loading = true;
      _loadError = null;
    });
    final raw = await SmapiLogAnalyzerService.loadFromFilePath(path);
    if (!mounted) return;
    if (!raw.found) {
      setState(() {
        _loading = false;
        _rawLog = null;
        _loadError = raw.errorMessage;
      });
      return;
    }
    _rawLog = raw;
    _isLocalAutoLog = false;
    _reanalyzeCurrentRawLog();
  }

  Color _issueColor(SmapiLogIssueType type) {
    switch (type) {
      case SmapiLogIssueType.runtimeError:
      case SmapiLogIssueType.incompatible:
      case SmapiLogIssueType.loadFailed:
        return const Color(0xFFDC2626);
      case SmapiLogIssueType.missingDependency:
      case SmapiLogIssueType.duplicateMod:
      case SmapiLogIssueType.invalidStructure:
        return const Color(0xFFD97706);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.86,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.medical_services_outlined,
                    color: Color(0xFFDC2626),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'SMAPI 红字崩溃急救箱',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '自动读取 SMAPI-latest.txt 并翻译红字报错与跳过原因',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '手动导入日志文件',
                    onPressed: _pickManualLogFile,
                    icon: const Icon(Icons.upload_file_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: '重新读取最新日志',
                    onPressed: _loadDefaultLog,
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_loading)
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_loadError != null || _report == null)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.description_outlined,
                            size: 48,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _loadError ?? '未读取到 SMAPI 日志',
                            textAlign: TextAlign.center,
                            style: const TextStyle(height: 1.5),
                          ),
                          const SizedBox(height: 14),
                          FilledButton.tonalIcon(
                            onPressed: _pickManualLogFile,
                            icon: const Icon(Icons.upload_file_rounded, size: 17),
                            label: const Text('手动选择 SMAPI-latest.txt'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView(
                    children: [
                      // 顶部运行概览卡片
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: (_report!.isHealthy
                                  ? const Color(0xFF1B8A5A)
                                  : const Color(0xFFDC2626))
                              .withValues(alpha: 0.09),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (_report!.isHealthy
                                    ? const Color(0xFF1B8A5A)
                                    : const Color(0xFFDC2626))
                                .withValues(alpha: 0.28),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  _report!.isHealthy
                                      ? Icons.check_circle_rounded
                                      : Icons.error_outline_rounded,
                                  size: 18,
                                  color: _report!.isHealthy
                                      ? const Color(0xFF1B8A5A)
                                      : const Color(0xFFDC2626),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _report!.isHealthy
                                        ? (_report!.resolvedIssues.isNotEmpty
                                            ? '当前活跃报错已清零！（已自动过滤 ${_report!.resolvedIssues.length} 条已卸载/已处理的历史报错）'
                                            : '日志很健康！未发现红字报错或跳过的模组')
                                        : '当前仍有 ${_report!.issues.length} 项待处理异常'
                                            '${_report!.resolvedIssues.isNotEmpty ? '（已过滤 ${_report!.resolvedIssues.length} 条已卸载/已处理）' : ''}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                      color: _report!.isHealthy
                                          ? const Color(0xFF1B8A5A)
                                          : const Color(0xFFB91C1C),
                                    ),
                                  ),
                                ),
                                TextButton.icon(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(
                                        text: _report!.buildReadableSummary(),
                                      ),
                                    );
                                    if (!context.mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('已复制中文诊断报告到剪贴板'),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.copy_rounded, size: 14),
                                  label: const Text(
                                    '复制报告',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'SMAPI ${_report!.smapiVersion.isEmpty ? "-" : _report!.smapiVersion}  •  '
                              '星露谷 ${_report!.gameVersion.isEmpty ? "-" : _report!.gameVersion}  •  '
                              '已加载 ${_report!.loadedModsCount} 个模组'
                              '${_report!.lastModified != null ? "  •  ${DateFormat('MM-dd HH:mm').format(_report!.lastModified!)}" : ""}',
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            if (_report!.logPath.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                '来源日志：${_report!.logPath}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.2,
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      ..._report!.issues.map((issue) {
                        final color = _issueColor(issue.type);
                        final canDisable = issue.matchedFolderName != null &&
                            issue.matchedEnabled == true &&
                            !_disabledInSession
                                .contains(issue.matchedFolderName);
                        final alreadyDisabledNow =
                            issue.matchedFolderName != null &&
                                _disabledInSession
                                    .contains(issue.matchedFolderName);
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: Padding(
                            padding: const EdgeInsets.all(11),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: color.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        issue.type.label,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: color,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        issue.modName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    if (issue.occurrences > 1)
                                      Text(
                                        '×${issue.occurrences}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: color,
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  issue.zhTitle,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  issue.zhAdvice,
                                  style: TextStyle(
                                    fontSize: 11.8,
                                    height: 1.4,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                ExpansionTile(
                                  tilePadding: EdgeInsets.zero,
                                  childrenPadding:
                                      const EdgeInsets.only(bottom: 6),
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    '查看英文日志原文',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.outline,
                                    ),
                                  ),
                                  children: [
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: theme
                                            .colorScheme.surfaceContainerHighest
                                            .withValues(alpha: 0.6),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: SelectableText(
                                        issue.rawMessage,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (canDisable)
                                      FilledButton.tonalIcon(
                                        style: FilledButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onPressed: () async {
                                          final folder =
                                              issue.matchedFolderName!;
                                          await widget
                                              .onDisableLocalMod(folder);
                                          if (!mounted) return;
                                          _disabledInSession.add(folder);
                                          _reanalyzeCurrentRawLog();
                                        },
                                        icon: const Icon(
                                          Icons.block_rounded,
                                          size: 14,
                                        ),
                                        label: const Text(
                                          '一键禁用该模组',
                                          style: TextStyle(fontSize: 11.5),
                                        ),
                                      )
                                    else if (alreadyDisabledNow)
                                      const Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(
                                          '已禁用',
                                          style: TextStyle(fontSize: 11),
                                        ),
                                      ),
                                    if (issue.missingDepIds.isNotEmpty)
                                      OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onPressed: () async {
                                          final depId =
                                              issue.missingDepIds.first;
                                          Navigator.pop(context);
                                          await widget.onSearchOrOpenMod(
                                            depId,
                                            knownNexusId: LocalModHealthService
                                                .knownNexusIdForUniqueId(depId),
                                          );
                                        },
                                        icon: const Icon(
                                          Icons.download_rounded,
                                          size: 14,
                                        ),
                                        label: Text(
                                          '补装 ${LocalModHealthService.friendlyNameForUniqueId(issue.missingDepIds.first)}',
                                          style:
                                              const TextStyle(fontSize: 11.5),
                                        ),
                                      )
                                    else if (issue.modName != 'SMAPI' &&
                                        issue.modName != 'game')
                                      OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onPressed: () async {
                                          Navigator.pop(context);
                                          await widget.onSearchOrOpenMod(
                                            issue.modName,
                                          );
                                        },
                                        icon: const Icon(
                                          Icons.open_in_new_rounded,
                                          size: 14,
                                        ),
                                        label: const Text(
                                          '去查原 MOD',
                                          style: TextStyle(fontSize: 11.5),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                      if (_report!.resolvedIssues.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Card(
                          margin: EdgeInsets.zero,
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.35),
                          child: ExpansionTile(
                            dense: true,
                            tilePadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 0,
                            ),
                            childrenPadding: const EdgeInsets.fromLTRB(
                              12,
                              0,
                              12,
                              10,
                            ),
                            leading: const Icon(
                              Icons.check_circle_outline_rounded,
                              size: 18,
                              color: Color(0xFF1B8A5A),
                            ),
                            title: Text(
                              '已自动过滤 ${_report!.resolvedIssues.length} 条历史报错（已卸载 / 已禁用 / 已补前置）',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              '上次启动游戏产生的旧日志记录，重新进一次游戏后 SMAPI 会自动覆盖刷新',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: theme.colorScheme.outline,
                              ),
                            ),
                            children: _report!.resolvedIssues
                                .map(
                                  (r) => Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF1B8A5A)
                                                .withValues(alpha: 0.14),
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            r.resolvedReason ?? '已处理',
                                            style: const TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFF1B8A5A),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            '${r.modName}：${r.zhTitle}',
                                            style: TextStyle(
                                              fontSize: 11.2,
                                              color: theme
                                                  .colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                      ],
                      if (_report!.updateHints.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          'SMAPI 日志提到的可更新模组（${_report!.updateHints.length} 个）：',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ..._report!.updateHints.map(
                          (u) => ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.system_update_alt_rounded,
                              size: 18,
                              color: Color(0xFF1B8A5A),
                            ),
                            title: Text(
                              u.modName,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '本地 v${u.currentVersion}  →  最新 v${u.latestVersion}',
                              style: const TextStyle(fontSize: 11.2),
                            ),
                            trailing: TextButton(
                              onPressed: () async {
                                Navigator.pop(context);
                                await widget.onSearchOrOpenMod(u.modName);
                              },
                              child: const Text('去更新'),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 3. 「模组方案 / 预设切换（Profiles）」管理弹窗
class ModProfilesSheet extends StatefulWidget {
  const ModProfilesSheet({
    super.key,
    required this.settingsService,
    required this.currentMods,
    required this.modsDir,
    required this.useAndroidShizuku,
    required this.onAppliedSwitch,
    this.getLatestCurrentMods,
  });

  final SettingsService settingsService;
  final List<LocalModHealthInput> currentMods;
  final String modsDir;
  final bool useAndroidShizuku;
  final Future<void> Function() onAppliedSwitch;
  final List<LocalModHealthInput> Function()? getLatestCurrentMods;

  @override
  State<ModProfilesSheet> createState() => _ModProfilesSheetState();
}

class _ModProfilesSheetState extends State<ModProfilesSheet> {
  bool _switching = false;

  List<LocalModHealthInput> get _liveMods =>
      widget.getLatestCurrentMods?.call() ?? widget.currentMods;

  Future<void> _promptSaveNewProfile() async {
    final nameCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final liveMods = _liveMods;
    final enabledCount = liveMods.where((m) => m.enabled).length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存当前模组组合为新方案'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '将记录当前已启用的 $enabledCount 个模组状态（其余 ${liveMods.length - enabledCount} 个保持禁用）。',
              style: const TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: nameCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '方案名称',
                hintText: '例如：单人重度美化、好友联机轻量档',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(
                labelText: '备注（选填）',
                hintText: '例如：SVE + 里奇赛德存档专用',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存方案'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final note = noteCtrl.text.trim();
    nameCtrl.dispose();
    noteCtrl.dispose();
    if (confirmed != true || name.isEmpty) return;

    final profile = ModProfileService.createFromCurrentMods(
      id: 'prof_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      note: note,
      mods: _liveMods,
    );
    await widget.settingsService.saveModProfile(profile);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已保存模组方案「$name」')),
    );
  }

  Future<void> _renameProfile(ModProfilePreset profile) async {
    final nameCtrl = TextEditingController(text: profile.name);
    final noteCtrl = TextEditingController(text: profile.note);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑方案名称与备注'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: '方案名称', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(labelText: '备注', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final newName = nameCtrl.text.trim();
    final newNote = noteCtrl.text.trim();
    nameCtrl.dispose();
    noteCtrl.dispose();
    if (ok != true || newName.isEmpty) return;
    await widget.settingsService.saveModProfile(
      profile.copyWith(
        name: newName,
        note: newNote,
        updatedAt: DateTime.now(),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _overwriteWithCurrent(ModProfilePreset profile) async {
    final updated = ModProfileService.createFromCurrentMods(
      id: profile.id,
      name: profile.name,
      note: profile.note,
      mods: _liveMods,
    );
    await widget.settingsService.saveModProfile(updated);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已用当前状态更新方案「${profile.name}」（含 ${updated.savedEnabledCount} 个已启用模组）',
        ),
      ),
    );
  }

  Future<void> _applyProfile(
    ModProfilePreset profile,
    ModProfileDiff diff,
  ) async {
    if (diff.isAlreadyMatching) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('切换到方案「${profile.name}」'),
        content: Text(
          '将自动执行以下变更：\n'
          '• 启用 ${diff.toEnableFolders.length} 个模组\n'
          '• 禁用 ${diff.toDisableFolders.length} 个模组'
          '${diff.missingInDiskCount > 0 ? '\n\n注：方案中有 ${diff.missingInDiskCount} 个模组目前已从本机卸载，将自动跳过。' : ''}',
          style: const TextStyle(height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始切换'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _switching = true);
    final res = await ModProfileService.applyProfileSwitch(
      diff: diff,
      modsDir: widget.modsDir,
      useAndroidShizuku: widget.useAndroidShizuku,
    );
    await widget.onAppliedSwitch();
    if (!mounted) return;
    setState(() => _switching = false);
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已切换至「${profile.name}」：成功变更 ${res.succeeded} 个模组${res.failed > 0 ? "（${res.failed} 个失败）" : ""}！',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profiles = widget.settingsService.modProfiles;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.80,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.layers_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '模组方案与预设切换',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '单人扩展档、好友联机档一键切换启停组合',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _switching ? null : _promptSaveNewProfile,
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('存当前组合', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              if (_switching) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
                const SizedBox(height: 4),
                const Text(
                  '正在批量切换模组启用状态，请稍候...',
                  style: TextStyle(fontSize: 12),
                ),
              ],
              const SizedBox(height: 12),
              if (profiles.isEmpty)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.style_outlined,
                            size: 48,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            '还没有保存任何模组方案',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '先点右上角「存当前组合」备份你现在的配置（例如“单人主档”），之后调好另一套联机配置再存一个“联机轻量档”，以后换档只需点一下！',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: profiles.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, idx) {
                      final prof = profiles[idx];
                      final diff = ModProfileService.computeSwitchDiff(
                        profile: prof,
                        currentMods: _liveMods,
                      );
                      return Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      prof.name,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  if (diff.isAlreadyMatching)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1B8A5A)
                                            .withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: const Text(
                                        '当前生效中',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF1B8A5A),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (prof.note.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  prof.note,
                                  style: TextStyle(
                                    fontSize: 11.8,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                '含 ${prof.savedEnabledCount} 个已启用模组  •  更新于 ${DateFormat('MM-dd HH:mm').format(prof.updatedAt)}'
                                '${!diff.isAlreadyMatching ? '  •  切换需改 ${diff.totalChanges} 项' : ''}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    onPressed: (_switching ||
                                            diff.isAlreadyMatching)
                                        ? null
                                        : () => _applyProfile(prof, diff),
                                    icon: const Icon(
                                      Icons.swap_horiz_rounded,
                                      size: 15,
                                    ),
                                    label: Text(
                                      diff.isAlreadyMatching ? '已匹配' : '一键切换',
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    onPressed: _switching
                                        ? null
                                        : () => _overwriteWithCurrent(prof),
                                    child: const Text(
                                      '覆写为当前',
                                      style: TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    onPressed: _switching
                                        ? null
                                        : () => _renameProfile(prof),
                                    child: const Text(
                                      '重命名',
                                      style: TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '删除方案',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _switching
                                        ? null
                                        : () async {
                                            await widget.settingsService
                                                .deleteModProfile(prof.id);
                                            if (mounted) setState(() {});
                                          },
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 18,
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 4. 「一键导出 MOD 分享清单」预览、复制与落盘弹窗
class ModShareListSheet extends StatefulWidget {
  const ModShareListSheet({
    super.key,
    required this.items,
  });

  final List<ShareModItem> items;

  @override
  State<ModShareListSheet> createState() => _ModShareListSheetState();
}

class _ModShareListSheetState extends State<ModShareListSheet> {
  ModShareFormat _format = ModShareFormat.communityText;
  bool _enabledOnly = true;
  late final TextEditingController _titleCtrl;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: '我的星露谷物语 MOD 分享清单');
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  String get _previewText => ModShareListService.generateShareText(
        items: widget.items,
        format: _format,
        enabledOnly: _enabledOnly,
        title: _titleCtrl.text.trim().isEmpty
            ? '我的星露谷物语 MOD 分享清单'
            : _titleCtrl.text.trim(),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = _previewText;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.ios_share_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '一键导出 MOD 分享清单',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '按大厅分类自动整理，可直接粘贴至小黑盒 / 小红书 / 贴吧 / 抖音',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _titleCtrl,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(
                  labelText: '清单标题',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('社区发帖文本', style: TextStyle(fontSize: 11.5)),
                    selected: _format == ModShareFormat.communityText,
                    onSelected: (_) =>
                        setState(() => _format = ModShareFormat.communityText),
                  ),
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('Markdown (.md)',
                        style: TextStyle(fontSize: 11.5)),
                    selected: _format == ModShareFormat.markdown,
                    onSelected: (_) =>
                        setState(() => _format = ModShareFormat.markdown),
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('仅导出已启用', style: TextStyle(fontSize: 11.5)),
                    selected: _enabledOnly,
                    onSelected: (v) => setState(() => _enabledOnly = v),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      content,
                      style: const TextStyle(fontSize: 12, height: 1.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: content));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('MOD 分享清单已复制到剪贴板，快去粘贴分享吧！'),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 17),
                      label: const Text('一键复制发帖'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final res =
                            await ModShareListService.exportShareListToFile(
                          content: content,
                          format: _format,
                        );
                        if (!context.mounted || res.cancelled) return;
                        if (res.saved) {
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text('清单已导出至：${res.location}'),
                              action: (!Platform.isAndroid &&
                                      res.targetDir.isNotEmpty)
                                  ? SnackBarAction(
                                      label: '打开文件夹',
                                      onPressed: () => ModExportService
                                          .openDirectoryInSystemExplorer(
                                        res.targetDir,
                                      ),
                                    )
                                  : null,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.save_alt_rounded, size: 17),
                      label: Text('导出 ${_format.extension} 文件'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
