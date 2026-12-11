import 'package:nx_base/nx_base.dart';
import 'package:storeship_core/storeship_core.dart';

import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/project_manager_dialog.dart';
import '../widgets/storeship_ui.dart';

/// Clean, read-focused Release History displayed as a chronological timeline.
class ReleasesPage extends ConsumerWidget {
  const ReleasesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ssColors;
    final project = ref.watch(currentProjectProvider);
    final rawReleases = ref.watch(releasesProvider);
    final onlineStatuses = ref.watch(onlineStatusProvider);
    final registry = ref.watch(channelRegistryProvider);

    if (project == null) {
      return EmptyProjectView(
        onCreate: () async {
          final created = await showProjectManagerDialog(
            context,
            initialCreating: true,
          );
          if (created != null && context.mounted) {
            context.go('/project');
          }
        },
      );
    }

    // Only show releases that have actually been published or packaged, newest first.
    final releases = rawReleases
        .where((ReleaseRecord r) => r.channelResults.isNotEmpty)
        .toList()
      ..sort((ReleaseRecord a, ReleaseRecord b) =>
          b.updatedAt.compareTo(a.updatedAt));

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 32),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '版本历史',
                  style: StoreShipTokens.pageTitle(c.foreground),
                ),
                const SizedBox(height: 4),
                Text(
                  '${project.name} · 共 ${releases.length} 条发版归档记录',
                  style: StoreShipTokens.meta(c.mutedForeground),
                ),
                const SizedBox(height: 24),
                if (releases.isEmpty)
                  StoreShipSurface(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '暂无发版记录。在「发布」页面完成发布或导出渠道包后，每个版本会自动按时间线归档于此。',
                      style: StoreShipTokens.body(c.mutedForeground),
                    ),
                  )
                else
                  for (int i = 0; i < releases.length; i++)
                    _TimelineReleaseItem(
                      release: releases[i],
                      onlineStatuses: onlineStatuses,
                      registry: registry,
                      isFirst: i == 0,
                      isLast: i == releases.length - 1,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ResolvedChannelState {
  const _ResolvedChannelState({
    required this.label,
    required this.dotColor,
    this.isApproved = false,
    this.isAuditing = false,
    this.isFailed = false,
  });

  final String label;
  final Color dotColor;
  final bool isApproved;
  final bool isAuditing;
  final bool isFailed;
}

class _TimelineReleaseItem extends StatelessWidget {
  const _TimelineReleaseItem({
    required this.release,
    required this.onlineStatuses,
    required this.registry,
    required this.isFirst,
    required this.isLast,
  });

  final ReleaseRecord release;
  final Map<String, OnlineStatusSnapshot> onlineStatuses;
  final ChannelRegistry registry;
  final bool isFirst;
  final bool isLast;

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  _ResolvedChannelState _resolveChannel(
    BuildContext context,
    String channelId,
    ChannelReleaseRecord record,
  ) {
    final c = context.ssColors;
    if (record.exportedApkPath.isNotEmpty) {
      return _ResolvedChannelState(
        label: '已导出',
        dotColor: c.mutedForeground,
      );
    }

    switch (record.status) {
      case ChannelReleaseStatus.failed:
        return _ResolvedChannelState(
          label: '失败',
          dotColor: c.destructive,
          isFailed: true,
        );
      case ChannelReleaseStatus.skipped:
        return _ResolvedChannelState(
          label: '跳过',
          dotColor: c.mutedForeground,
        );
      case ChannelReleaseStatus.cancelled:
        return _ResolvedChannelState(
          label: '取消',
          dotColor: c.mutedForeground,
        );
      case ChannelReleaseStatus.running:
        return _ResolvedChannelState(
          label: '运行中',
          dotColor: c.primary,
        );
      case ChannelReleaseStatus.pending:
        return _ResolvedChannelState(
          label: '待执行',
          dotColor: c.mutedForeground,
        );
      case ChannelReleaseStatus.submitted:
        final online = onlineStatuses[channelId];
        if (online != null && online.queryState == QueryState.success) {
          if (online.onShelfVersionCode >= release.versionCode) {
            return _ResolvedChannelState(
              label: '已上架',
              dotColor: context.ssEmerald,
              isApproved: true,
            );
          }
          if (online.auditStatus == AuditStatus.offShelf) {
            return _ResolvedChannelState(
              label: '已下架',
              dotColor: c.destructive,
              isFailed: true,
            );
          }
          if (online.auditStatus == AuditStatus.rejected &&
              (online.versionCode == release.versionCode ||
                  online.versionCode == 0)) {
            return _ResolvedChannelState(
              label: '已驳回',
              dotColor: c.destructive,
              isFailed: true,
            );
          }
          if (online.auditStatus == AuditStatus.auditing) {
            return _ResolvedChannelState(
              label: '审核中',
              dotColor: context.ssAmber,
              isAuditing: true,
            );
          }
        }
        return _ResolvedChannelState(
          label: '已提交',
          dotColor: context.ssAmber,
          isAuditing: true,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final resolvedEntries =
        <(String, ChannelReleaseRecord, _ResolvedChannelState)>[
      for (final entry in release.channelResults.entries)
        (
          entry.key,
          entry.value,
          _resolveChannel(context, entry.key, entry.value),
        ),
    ];

    final hasFailed = resolvedEntries.any((e) => e.$3.isFailed);
    final hasAuditing = resolvedEntries.any((e) => e.$3.isAuditing);
    final hasApproved = resolvedEntries.any((e) => e.$3.isApproved);

    final Color nodeColor = hasFailed
        ? c.destructive
        : hasAuditing
            ? context.ssAmber
            : hasApproved
                ? context.ssEmerald
                : c.mutedForeground.withValues(alpha: 0.55);

    final desc = release.notes.updateDesc.trim();

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Left timestamp + version column
          SizedBox(
            width: 112,
            child: Padding(
              padding: const EdgeInsets.only(top: 15, right: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Text(
                    _formatDate(release.updatedAt),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.foreground,
                      fontFeatures: StoreShipTokens.tabularNums,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _formatTime(release.updatedAt),
                    style: TextStyle(
                      fontSize: 11,
                      color: c.mutedForeground,
                      fontFeatures: StoreShipTokens.tabularNums,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'v${release.versionName} (${release.versionCode})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: c.primary,
                      fontFeatures: StoreShipTokens.tabularNums,
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Vertical timeline rail + status node
          SizedBox(
            width: 22,
            child: Column(
              children: <Widget>[
                Container(
                  width: 1.5,
                  height: 19,
                  color: isFirst ? Colors.transparent : context.ssDivider,
                ),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: nodeColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: c.background,
                      width: 2,
                    ),
                  ),
                ),
                Expanded(
                  child: Container(
                    width: 1.5,
                    color: isLast ? Colors.transparent : context.ssDivider,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),

          // Right minimal release card
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 14),
              child: StoreShipSurface(
                padding: const EdgeInsets.all(15),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (desc.isNotEmpty) ...<Widget>[
                      Text(
                        desc,
                        style: StoreShipTokens.body(c.foreground),
                      ),
                      if (release.notes.screenshots.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          '${release.notes.screenshots.length} 张市场图',
                          style: StoreShipTokens.meta(c.mutedForeground),
                        ),
                      ],
                    ] else if (release.notes.screenshots.isNotEmpty)
                      Text(
                        '${release.notes.screenshots.length} 张市场图',
                        style: StoreShipTokens.meta(c.mutedForeground),
                      ),
                    if (resolvedEntries.isNotEmpty) ...<Widget>[
                      if (desc.isNotEmpty ||
                          release.notes.screenshots.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 12),
                        Divider(
                          height: 1,
                          thickness: 0.75,
                          color: context.ssDivider,
                        ),
                        const SizedBox(height: 10),
                      ],
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          for (final item in resolvedEntries)
                            _ChannelResultChip(
                              shortName: _shortChannelName(
                                item.$1,
                                registry.byId(item.$1)?.displayName ?? item.$1,
                              ),
                              fullName: registry.byId(item.$1)?.displayName ??
                                  item.$1,
                              record: item.$2,
                              resolved: item.$3,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _shortChannelName(String channelId, String fallback) {
  return switch (channelId) {
    'huawei' => '华为',
    'honor' => '荣耀',
    'xiaomi' => '小米',
    'oppo' => 'OPPO',
    'vivo' => 'vivo',
    'tencent' => '应用宝',
    'official' => '官网',
    _ => fallback,
  };
}

class _ChannelResultChip extends StatelessWidget {
  const _ChannelResultChip({
    required this.shortName,
    required this.fullName,
    required this.record,
    required this.resolved,
  });

  final String shortName;
  final String fullName;
  final ChannelReleaseRecord record;
  final _ResolvedChannelState resolved;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final tooltipText = record.errorMessage.isNotEmpty
        ? '$fullName · ${resolved.label}\n${record.errorMessage}'
        : '$fullName · ${resolved.label}';

    return Tooltip(
      tooltip: TooltipContainer(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Text(
            tooltipText,
            style: const TextStyle(fontSize: 12, height: 1.4),
          ),
        ),
      ).call,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: c.muted.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: resolved.isFailed
                ? c.destructive.withValues(alpha: 0.35)
                : c.border,
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: resolved.dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              shortName,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: c.foreground,
              ),
            ),
            if (resolved.isFailed && record.errorMessage.isNotEmpty) ...<Widget>[
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  record.errorMessage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.destructive),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
